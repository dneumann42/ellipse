
import std/[monotimes, os]
import sdl3
import vmath
import ../drawing/artist2d

type
  GuiDiagnostics* = object
    timingState: int = -1
    traceState: int = -1
    logFile: File
    logTried: bool
    stageEventNs*, stageBeginNs*, stageBuildNs*, stagePaintNs*: int64
    afterBeginTicks*: int64
    waitNs*, drainNs*, ensureNs*, routeNs*: int64
    evtMotion*, evtResize*, evtPixel*, evtExpose*, evtOther*: int
    oldestResizeAgeMs*: int64 = -1
    oldestResizeTs: uint64
    firstResizeW*, firstResizeH*, lastResizeW*, lastResizeH*: int32
    drawable*: (int, int)
    blockedCount*: int
    blockedStartTicks*: int64
    lastBlockedCount*: int
    lastBlockedMs*: int64
    framesSincePrint*: int
    skippedSincePrint*: int
    stampIterStart*, stampAfterUpdate*, stampAfterBeginDraw*,
      stampAfterDraw*: int64
    endDrawNs*, iterNs*, hookDrawNs*: int64
    timeoutMs*: int32
    polls*, slowPolls*: int
    maxPollUs*: int64
    lastResizePrintTicks*: int64
    reallocThisFrame*: bool

  ResizeInfo* = object
    resized*: bool
    windowSize*: Vec2
    canvasSize*: (int, int)
    canvasScale*: float32
    fullPaint*: bool
    fontFlushes*: int

var guiDiagnostics*: GuiDiagnostics = GuiDiagnostics(
  timingState: -1, traceState: -1, oldestResizeAgeMs: -1)

proc enabled*(d: var GuiDiagnostics): bool =
  if d.timingState < 0:
    d.timingState = (if getEnv("ELLIPSE_TIMING") notin ["", "0"]: 1 else: 0)
  result = d.timingState == 1

proc traceEnabled*(d: var GuiDiagnostics): bool =
  if d.traceState < 0:
    d.traceState = (if getEnv("ELLIPSE_TIMING") == "2": 1 else: 0)
  result = d.traceState == 1

proc log(d: var GuiDiagnostics): File =
  if not d.logTried:
    d.logTried = true
    let path = getEnv("ELLIPSE_TIMING_LOG", "ellipse-timing.log")
    try:
      d.logFile = open(path, fmWrite)
    except IOError:
      d.logFile = nil
  result = d.logFile

proc beginUpdate*(d: var GuiDiagnostics; timeoutMs: int32) =
  d.timeoutMs = timeoutMs
  d.polls = 0
  d.maxPollUs = 0
  d.evtMotion = 0; d.evtResize = 0; d.evtPixel = 0
  d.evtExpose = 0; d.evtOther = 0
  d.oldestResizeAgeMs = -1
  d.oldestResizeTs = 0
  d.firstResizeW = 0; d.firstResizeH = 0
  d.lastResizeW = 0; d.lastResizeH = 0

proc noteEvent*(d: var GuiDiagnostics; ev: Event) =
  case ev.type
  of EVENT_MOUSE_MOTION: inc d.evtMotion
  of EVENT_WINDOW_RESIZED:
    inc d.evtResize
    if d.evtResize == 1:
      d.firstResizeW = ev.window.data1
      d.firstResizeH = ev.window.data2
    d.lastResizeW = ev.window.data1
    d.lastResizeH = ev.window.data2
    if d.oldestResizeTs == 0 or ev.window.timestamp < d.oldestResizeTs:
      d.oldestResizeTs = ev.window.timestamp
  of EVENT_WINDOW_PIXEL_SIZE_CHANGED:
    inc d.evtPixel
    if d.oldestResizeTs == 0 or ev.window.timestamp < d.oldestResizeTs:
      d.oldestResizeTs = ev.window.timestamp
  of EVENT_WINDOW_EXPOSED: inc d.evtExpose
  else: inc d.evtOther

proc finishDrain*(d: var GuiDiagnostics; drainNs: int64) =
  d.drainNs = drainNs
  if d.oldestResizeTs > 0:
    let nowNs = getTicksNS()
    d.oldestResizeAgeMs = if nowNs >= d.oldestResizeTs:
      int64((nowNs - d.oldestResizeTs) div 1_000_000) else: 0

proc printResize*(d: var GuiDiagnostics; artist: Artist2D;
                  info: ResizeInfo): bool =
  if not (d.enabled and info.resized): return false
  let printTicks = getMonoTime().ticks
  let gapMs = if d.lastResizePrintTicks > 0:
    (printTicks - d.lastResizePrintTicks) div 1_000_000 else: 0
  d.lastResizePrintTicks = printTicks
  let otherUpdateUs = if d.afterBeginTicks > 0:
    (d.stampAfterUpdate - d.afterBeginTicks - d.stageBuildNs) div 1000 else: 0
  let beginDrawUs = (d.stampAfterBeginDraw - d.stampAfterUpdate) div 1000
  let stats = artist.lastFrameStats
  let logFile = d.log()
  if logFile != nil:
    writeLine(logFile, "gui resize frame: gap=", gapMs,
      "ms iterUs=", d.iterNs div 1000,
      " toMs=", d.timeoutMs, " polls=", d.polls,
      " maxPollUs=", d.maxPollUs, " slowPolls=", d.slowPolls,
      " sdl=", getVersion(),
      " waitUs=", d.waitNs div 1000,
      " drainUs=", d.drainNs div 1000,
      " ev[mot=", d.evtMotion, ",rsz=", d.evtResize,
      ",px=", d.evtPixel, ",exp=", d.evtExpose,
      ",oth=", d.evtOther, "]",
      " oldestRszAgeMs=", d.oldestResizeAgeMs,
      " span=", d.lastResizeW - d.firstResizeW,
      "x", d.lastResizeH - d.firstResizeH,
      " ensureUs=", d.ensureNs div 1000,
      " routeUs=", d.routeNs div 1000,
      " beginUs=", d.stageBeginNs div 1000,
      " otherUpdUs=", otherUpdateUs,
      " beginDrawUs=", beginDrawUs,
      " buildUs=", d.stageBuildNs div 1000,
      " paintUs=", d.stagePaintNs div 1000,
      " hookDrawUs=", d.hookDrawNs div 1000,
      " endUs=", d.endDrawNs div 1000,
      " prevAcqUs=", stats.acquireNs div 1000,
      " prevUpUs=", stats.uploadNs div 1000,
      " prevSubUs=", stats.submitNs div 1000,
      " prevSwap=", stats.swapW, "x", stats.swapH,
      " blocked=", d.lastBlockedCount, " for ", d.lastBlockedMs,
      "ms frames=", d.framesSincePrint,
      " skipped=", d.skippedSincePrint,
      " realloc=", d.reallocThisFrame,
      " fullPaint=", info.fullPaint,
      " glyphFlush=", info.fontFlushes,
      " win=", info.windowSize, " drawable=", d.drawable,
      " canvas=", info.canvasSize, " scale=", info.canvasScale)
    flushFile(logFile)
  d.reallocThisFrame = false
  d.framesSincePrint = 0
  d.skippedSincePrint = 0
  d.slowPolls = 0
  d.lastBlockedCount = 0
  d.lastBlockedMs = 0
  result = true

proc traceIteration*(d: var GuiDiagnostics; artist: Artist2D;
                    active, blocked: bool; windowSize, lastPresentWin: Vec2) =
  if not d.traceEnabled: return
  let traceFile = d.log()
  if traceFile == nil: return
  writeLine(traceFile, "iter t=", d.stampIterStart div 1000,
    " durUs=", (getMonoTime().ticks - d.stampIterStart) div 1000,
    " active=", active, " blocked=", blocked,
    " waitUs=", d.waitNs div 1000, " toMs=", d.timeoutMs,
    " polls=", d.polls, " maxPollUs=", d.maxPollUs,
    " drainUs=", d.drainNs div 1000,
    " ev[mot=", d.evtMotion, ",rsz=", d.evtResize,
    ",px=", d.evtPixel, ",exp=", d.evtExpose,
    ",oth=", d.evtOther, "] ageMs=", d.oldestResizeAgeMs,
    " ensureUs=", d.ensureNs div 1000,
    " routeUs=", d.routeNs div 1000,
    " beginUs=", d.stageBeginNs div 1000,
    " buildUs=", d.stageBuildNs div 1000,
    " paintUs=", d.stagePaintNs div 1000,
    " acqUs=", artist.lastFrameStats.acquireNs div 1000,
    " upUs=", artist.lastFrameStats.uploadNs div 1000,
    " subUs=", artist.lastFrameStats.submitNs div 1000,
    " swap=", artist.lastFrameStats.swapW, "x",
    artist.lastFrameStats.swapH,
    " win=", windowSize.x, "x", windowSize.y,
    " dWin=", int32(windowSize.x - lastPresentWin.x), "x",
    int32(windowSize.y - lastPresentWin.y))
  flushFile(traceFile)
