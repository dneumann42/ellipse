import std/[math, monotimes, options, os, times]
import sdl3
import plugnim
import ./applications
import ./ui/widgets/[context, tooltip, debugOverlay]
import ./drawing/artist2d
import ./benchmarking/guiTiming
import ./input/sdlWidgetInput
export sdlWidgetInput
import ./platform/cursors
import ./platform/fdwatch
import ./ui/externalOverlays
export externalOverlays

proc popPumpEvents(): seq[Event]

const
  guiPumpCapacity = 4096
  guiPumpTextCapacity = 4096

var
  guiPumpBuf: ptr UncheckedArray[Event]
  guiPumpHead, guiPumpTail, guiPumpLen: int
  guiPumpMutex: SdlMutex
  guiPumpCond: SdlCondition
  guiPumpStop: bool
  guiPumpStarted: bool
  guiPumpThread: Thread[void]
  guiPumpTextBuf: ptr UncheckedArray[ptr byte]
  guiPumpTextHead, guiPumpTextTail, guiPumpTextLen: int

proc dupSharedText(p: cstring): cstring =
  if p.isNil:
    return nil
  let chars = cast[ptr UncheckedArray[char]](p)
  if chars[0] == '\0':
    return nil
  var n = 0
  while chars[n] != '\0':
    inc n
  result = cast[cstring](allocShared(n + 1))
  copyMem(result, p, n + 1)

proc freeSharedText(p: cstring) =
  if not p.isNil:
    freeShared(cast[ptr byte](p))

proc enqueuePumpTextLocked(p: cstring) =
  guiPumpTextBuf[guiPumpTextTail] = cast[ptr byte](p)
  guiPumpTextTail = (guiPumpTextTail + 1) mod guiPumpTextCapacity
  inc guiPumpTextLen

proc dequeuePumpTextLocked(): cstring =
  if guiPumpTextLen == 0:
    return nil
  result = cast[cstring](guiPumpTextBuf[guiPumpTextHead])
  guiPumpTextBuf[guiPumpTextHead] = nil
  guiPumpTextHead = (guiPumpTextHead + 1) mod guiPumpTextCapacity
  dec guiPumpTextLen

proc takePumpTextLocked(): cstring =
  dequeuePumpTextLocked()

proc processEvents*(app: var Application) =
  if guiPumpStarted:
    for queued in popPumpEvents():
      if queued.type == EVENT_QUIT:
        app.stop()
      if queued.type == EVENT_TEXT_INPUT:
        freeSharedText(queued.text.text)
    return
  var event: Event
  while pollEvent(event):
    if event.type == EVENT_QUIT:
      app.stop()

const
  GuiFallbackSize = vec2(1280.0'f32, 720.0'f32)
  GuiDefaultFont = staticRead("../../assets/fonts/inter/Inter-Regular.ttf")
  GuiCodeFont = staticRead("../../assets/fonts/liberation-mono/LiberationMono-Regular.ttf")
  GuiSymbolFont = staticRead("../../assets/fonts/dejavu/DejaVuSans-Symbols.ttf")
  GuiIconFont = staticRead("../../assets/fonts/lucide/lucide.ttf")

var
  guiActive* = true
  guiLastScene: EllipseScene = InvalidScene
  guiOverlayOnly = false
  guiExternalOnly = false
  guiForcePresent = false
  guiPaintedCanvas = false
  guiCanvas: Canvas
  guiCanvasSize: (int, int)
  guiCanvasPixelScale: float32
  guiResizeEvents: int
  guiLastLogicalChangeTicks: int64
  guiLastGrowTicks: int64
  guiLastPresentTicks*: int64
  guiSkipPresentUntil: int64
  guiPresentIntervalNs: int64 = 8_000_000
  guiPresentBlocked*: bool
  guiResizeInFlight: bool
  guiLastPresentWinW*, guiLastPresentWinH*: float32
  guiBlockedBuilt: bool
  guiBlockedBuiltSize: Vec2
  guiDirectWindow: bool
  guiResizedThisFrame: bool
  guiWindowSize* = GuiFallbackSize

proc setGuiDirectToWindow*(on: bool) =
  guiDirectWindow = on

proc guiViewport(): bumpy.Rect =
  rect(0, 0, guiWindowSize.x, guiWindowSize.y)

proc refreshGuiWindowSize(artist: Artist2D) =
  try:
    let size = artist.windowSize()
    if size.x > 0 and size.y > 0:
      guiWindowSize = size
  except CatchableError:
    discard

proc presentGuiCanvas(artist: Artist2D; ui: var WidgetUi) =
  artist.setTarget(nil, none(chroma.Color), some(guiWindowSize), some(Stretch))
  let scale = ui.gui.runtime.canvasScale
  if scale > 0:
    let canvasSize = guiCanvas.size
    let region = rect(0, 0, min(canvasSize.x, guiWindowSize.x * scale),
      min(canvasSize.y, guiWindowSize.y * scale))
    artist.draw(guiCanvas.texture.sprite(region), guiViewport())
  else:
    artist.draw(guiCanvas, guiViewport())
  ui.drawDebugOverlay(artist, guiViewport())

proc drawGuiOverlayOnly*(ui: var WidgetUi; app: Application; artist: Artist2D) =
  if streamMode: return
  if guiOverlayOnly:
    guiOverlayOnly = false
    artist.beginFrame()
    if guiDirectWindow:
      ui.gui.replayResolvedWindow(artist, some(ui.theme.background))
      ui.drawDebugOverlay(artist, guiViewport())
    else:
      presentGuiCanvas(artist, ui)
    if not artist.endFrame():
      ui.retryDebugOverlay(getMonoTime().ticks)
  if guiExternalOnly:
    guiExternalOnly = false
    ui.renderExternalOverlays(artist, app.window)

proc recordGuiPresent*(ui: var WidgetUi; artist: Artist2D; now: int64) =
  let stats = artist.lastFrameStats
  if not streamMode and stats.swapW > 0 and stats.swapH > 0:
    ui.gui.runtime.noteUiPresent(now)

proc retryGuiPresent*(ui: var WidgetUi) =
  if guiPaintedCanvas: ui.gui.runtime.restorePaintDamage()

proc roundUpCanvas(v: int): int = ((max(1, v) + 255) div 256) * 256

proc canvasTarget(needed: int): int =
  roundUpCanvas(needed + max(256, needed div 4))

proc drawableScale(size: (int, int); window: Vec2): float32 =
  if window.x <= 0 or window.y <= 0: 1'f32
  else: min(size[0].float32 / window.x, size[1].float32 / window.y)

proc ensureGuiCanvas(ui: var WidgetUi; artist: Artist2D; app: Application) =
  let oldWindowSize = guiWindowSize
  refreshGuiWindowSize(artist)
  var needed = guiCanvasSize
  try:
    let drawable = artist.drawableSize()
    if drawable.x > 0 and drawable.y > 0:
      needed = (int(drawable.x), int(drawable.y))
  except CatchableError:
    discard
  if needed == (0, 0):
    needed = (max(1, int(ceil(guiWindowSize.x))),
              max(1, int(ceil(guiWindowSize.y))))
  guiDiagnostics.drawable = needed
  let logicalChanged = guiWindowSize != oldWindowSize
  let nowTicks = getMonoTime().ticks
  if logicalChanged:
    guiResizedThisFrame = true
    guiLastLogicalChangeTicks = nowTicks
    guiResizeInFlight = true
  if guiCanvas == nil:
    let size = (canvasTarget(needed[0]), canvasTarget(needed[1]))
    guiCanvas = artist.createCanvas(size[0], size[1])
    guiLastGrowTicks = nowTicks
    guiCanvasSize = size
    guiCanvasPixelScale = drawableScale(needed, guiWindowSize)
    ui.gui.runtime.canvasScale = guiCanvasPixelScale
    ui.gui.damageAll()
    ui.gui.requestFrame()
    return
  let ratio = drawableScale(needed, guiWindowSize)
  var ratioChanged = guiCanvasPixelScale <= 0 or
    abs(ratio - guiCanvasPixelScale) > 0.1'f32 * guiCanvasPixelScale
  let outgrown = needed[0] > guiCanvasSize[0] or needed[1] > guiCanvasSize[1]
  if guiCanvasPixelScale > 0 and not outgrown and
      abs(ratio - guiCanvasPixelScale) > 0.01'f32 * guiCanvasPixelScale:
    # canvas still fits, so drift (fractional scale, monitor move) needs
    # no realloc - remap + full repaint re-rasterises glyphs. skipping
    # this upscales the old canvas on present and text goes soft.
    guiCanvasPixelScale = ratio
    ui.gui.runtime.canvasScale = ratio
    ui.gui.damageAll()
    ui.gui.requestFrame()
    ratioChanged = false
  ## Throttle growth reallocs by time since the last one, not by
  ## time since the last drag move: the old rule deferred for the
  ## whole drag (moves kept resetting the 150ms window), leaving a
  ## stretched stale canvas until release. Now the canvas sharpens
  ## at the latest size at most every 120ms during a drag.
  let deferGrow = outgrown and not ratioChanged and
    guiLastGrowTicks > 0 and
    nowTicks - guiLastGrowTicks < 120_000_000
  if deferGrow:
    ui.gui.wakeIn(initDuration(
      nanoseconds = 120_000_000 - (nowTicks - guiLastGrowTicks)))
    ui.gui.requestFrame()
  elif outgrown or ratioChanged:
    var size = (max(guiCanvasSize[0], canvasTarget(needed[0])),
                max(guiCanvasSize[1], canvasTarget(needed[1])))
    if ratioChanged and not outgrown:
      size = (canvasTarget(needed[0]), canvasTarget(needed[1]))
    artist.resize(guiCanvas, size[0], size[1])
    guiLastGrowTicks = nowTicks
    guiCanvasSize = size
    guiCanvasPixelScale = ratio
    ui.gui.runtime.canvasScale = guiCanvasPixelScale
    ui.gui.damageAll()
    ui.gui.requestFrame()
    guiResizedThisFrame = true
    guiDiagnostics.reallocThisFrame = true
  elif logicalChanged:
    ui.gui.requestFrame()

proc waitTimeout(ui: var WidgetUi): int32 =
  if guiPresentBlocked: return 1
  if ui.gui.frameWanted():
    let now = getMonoTime().ticks
    if guiSkipPresentUntil > now:
      return int32(min((guiSkipPresentUntil - now + 999_999) div 1_000_000,
        int64(high(int32))))
    return 0
  let now = getMonoTime().ticks
  let overlay = ui.debugOverlayWake(now)
  var next = ui.gui.nextWake()
  if overlay.isSome and (next.isNone or overlay.get < next.get):
    next = overlay
  var wait = -1'i32
  if next.isSome:
    let remaining = next.get - now
    wait = if remaining <= 0: 0'i32
           else: int32(min((remaining + 999_999) div 1_000_000,
             int64(high(int32))))
  if guiResizeInFlight:
    let cap = int32(max(1'i64, guiPresentIntervalNs div 1_000_000))
    if wait < 0 or wait > cap: wait = cap
  if ui.externalOverlays.overlayActive:
    if wait < 0 or wait > 8: wait = 8
  wait

proc printGuiTiming(artist: Artist2D; ui: var WidgetUi) =
  let info = ResizeInfo(resized: guiResizedThisFrame,
    windowSize: guiWindowSize, canvasSize: guiCanvasSize,
    canvasScale: ui.gui.runtime.canvasScale,
    fullPaint: ui.gui.runtime.lastPaintFull,
    fontFlushes: if ui.font != nil: ui.font.flushes else: 0)
  if guiDiagnostics.printResize(artist, info):
    guiResizedThisFrame = false
    if ui.font != nil: ui.font.flushes = 0

proc eventPump() {.thread.} =
  var ev: Event
  while true:
    lockMutex(guiPumpMutex)
    let stopping = guiPumpStop
    unlockMutex(guiPumpMutex)
    if stopping: break
    if waitEventTimeout(ev, 16):
      while true:
        var textCopy: cstring = nil
        if ev.type == EVENT_TEXT_INPUT:
          textCopy = dupSharedText(ev.text.text)
          ev.text.text = nil
        lockMutex(guiPumpMutex)
        if guiPumpLen == guiPumpCapacity:
          if guiPumpBuf[guiPumpHead].type == EVENT_TEXT_INPUT:
            freeSharedText(dequeuePumpTextLocked())
          guiPumpHead = (guiPumpHead + 1) mod guiPumpCapacity
        else:
          inc guiPumpLen
        if ev.type == EVENT_TEXT_INPUT:
          enqueuePumpTextLocked(textCopy)
        guiPumpBuf[guiPumpTail] = ev
        guiPumpTail = (guiPumpTail + 1) mod guiPumpCapacity
        unlockMutex(guiPumpMutex)
        signalCondition(guiPumpCond)
        if not pollEvent(ev): break

proc popPumpEvents(): seq[Event] =
  lockMutex(guiPumpMutex)
  result = newSeq[Event](guiPumpLen)
  for i in 0 ..< guiPumpLen:
    result[i] = guiPumpBuf[(guiPumpHead + i) mod guiPumpCapacity]
    if result[i].type == EVENT_TEXT_INPUT:
      result[i].text.text = takePumpTextLocked()
  guiPumpHead = 0
  guiPumpTail = 0
  guiPumpLen = 0
  unlockMutex(guiPumpMutex)

proc startEventPump() =
  if guiPumpStarted: return
  guiPumpStarted = true
  guiPumpMutex = createMutex()
  guiPumpCond = createCondition()
  guiPumpBuf = cast[ptr UncheckedArray[Event]](allocShared0(
    guiPumpCapacity * sizeof(Event)))
  guiPumpTextBuf = cast[ptr UncheckedArray[ptr byte]](allocShared0(
    guiPumpTextCapacity * sizeof(ptr byte)))
  guiPumpTextHead = 0
  guiPumpTextTail = 0
  guiPumpTextLen = 0
  guiPumpHead = 0
  guiPumpTail = 0
  guiPumpLen = 0
  guiPumpStop = false
  createThread(guiPumpThread, eventPump)

proc stopEventPump*() =
  destroyCursors()
  stopFdWatch()
  if not guiPumpStarted: return
  lockMutex(guiPumpMutex)
  guiPumpStop = true
  unlockMutex(guiPumpMutex)
  broadcastCondition(guiPumpCond)
  joinThread(guiPumpThread)
  lockMutex(guiPumpMutex)
  for i in 0 ..< guiPumpTextLen:
    freeSharedText(cast[cstring](guiPumpTextBuf[
      (guiPumpTextHead + i) mod guiPumpTextCapacity]))
  guiPumpTextLen = 0
  guiPumpTextHead = 0
  guiPumpTextTail = 0
  unlockMutex(guiPumpMutex)
  guiPumpStarted = false
  guiPumpStop = false

plugin GUI:
  proc load*(app: Application, ui: var WidgetUi, artist: Artist2D) {.order: -100.} =
    if app.headless: return
    ui.externalOverlays.enabled = true
    ui.externalOverlays.parentWindow = app.window
    activateCursors()
    when not defined(windows): startEventPump()
    if ui.font == nil:
      ui.font = artist.loadWidgetFontData(GuiDefaultFont,
        fallbacks = [GuiSymbolFont], icons = [GuiIconFont])
    if ui.codeFont.isNil:
      ui.codeFont = artist.loadWidgetFontData(GuiCodeFont,
        fallbacks = [GuiSymbolFont])
    if ui.theme == WidgetTheme():
      ui.theme = darkWidgets()
    if ui.tipDelay == initDuration(milliseconds = 0):
      ui.tipDelay = defaultTipDelay
    let displayMode = getCurrentDisplayMode(
      getDisplayForWindow(app.window))
    if displayMode != nil and displayMode.refresh_rate > 0:
      let interval = int64(1_000_000_000.0 / displayMode.refresh_rate.float64)
      guiPresentIntervalNs = clamp(interval, 4_000_000, 17_000_000)
    discard startTextInput(app.window)
    if getEnv("ELLIPSE_DEBUG").len > 0 and getEnv("ELLIPSE_DEBUG") != "0":
      ui.gui.debug = true

  proc update*(app: var Application, ui: var WidgetUi, uiInput: var WidgetInput,
               artist: Artist2D, root: var WidgetNode, scenes: SceneStack) {.order: -100.} =
    if app.headless: return
    let currentScene = scenes.currentScene()
    if currentScene != guiLastScene:
      guiLastScene = currentScene
      ui.gui.damageAll()
      ## slots keyed by parent+name+occurrence: reuse would replay previous
      ## scene's segment (menu title in editor toolbar). invalidate all once.
      ui.gui.invalidateAll()
      ui.gui.requestFrame()
    when not defined(windows):
      if not guiPumpStarted: startEventPump()
    clearGuiEdges(uiInput)
    guiResizeEvents = 0
    var changed = false
    var event: Event
    let timeout = ui.waitTimeout()
    guiDiagnostics.beginUpdate(timeout)
    let waitStart = getMonoTime().ticks
    var pendingEvents: seq[Event]
    when defined(windows):
      # Win32 messages must be pumped by the thread that owns the HWND.
      let ready = if timeout == 0: pollEvent(event) else: waitEventTimeout(event, timeout)
      if ready:
        while true:
          if event.type == EVENT_TEXT_INPUT:
            event.text.text = dupSharedText(event.text.text)
          pendingEvents.add event
          if not pollEvent(event): break
    else:
      lockMutex(guiPumpMutex)
      while guiPumpLen == 0 and timeout != 0:
        let beforeWait = getMonoTime().ticks
        if timeout < 0:
          waitCondition(guiPumpCond, guiPumpMutex)
        else:
          let leftMs = timeout - int32((beforeWait - waitStart) div 1_000_000)
          if leftMs <= 0: break
          discard waitConditionTimeout(guiPumpCond, guiPumpMutex, leftMs)
        let waitedUs = (getMonoTime().ticks - beforeWait) div 1000
        if waitedUs > guiDiagnostics.maxPollUs: guiDiagnostics.maxPollUs = waitedUs
        if waitedUs > 16_000: inc guiDiagnostics.slowPolls
        inc guiDiagnostics.polls
      pendingEvents = newSeq[Event](guiPumpLen)
      for i in 0 ..< guiPumpLen:
        pendingEvents[i] = guiPumpBuf[(guiPumpHead + i) mod guiPumpCapacity]
        if pendingEvents[i].type == EVENT_TEXT_INPUT:
          pendingEvents[i].text.text = takePumpTextLocked()
      guiPumpHead = 0
      guiPumpTail = 0
      guiPumpLen = 0
      unlockMutex(guiPumpMutex)
    guiDiagnostics.waitNs = if timeout != 0: getMonoTime().ticks - waitStart else: 0
    let drainStart = getMonoTime().ticks
    var parentPointerChanged = false
    for queuedEvent in pendingEvents:
      event = queuedEvent
      if event.isPointerEvent: parentPointerChanged = true
      if event.isDisplayChange and ui.externalOverlays.overlayActive:
        ui.externalOverlays.displaysChanged = true
        changed = true
      if event.type in [EVENT_WINDOW_MOVED, EVENT_WINDOW_DISPLAY_CHANGED] and
          ui.externalOverlays.overlayActive:
        if event.type == EVENT_WINDOW_DISPLAY_CHANGED:
          ui.externalOverlays.displaysChanged = true
        changed = true
      if guiDiagnostics.enabled():
        guiDiagnostics.noteEvent(event)
      case event.type
      of EVENT_QUIT:
        app.stop()
        changed = true
      of EVENT_WINDOW_CLOSE_REQUESTED:
        if event.window.windowID == getWindowID(app.window):
          app.stop()
        changed = true
      of EVENT_KEY_DOWN, EVENT_KEY_UP:
        if event.key.scancode == SCANCODE_F12 and event.key.windowID == getWindowID(app.window):
          if event.type == EVENT_KEY_DOWN and not event.key.repeat:
            ui.gui.debug = not ui.gui.debug
        else: discard applySdlEvent(uiInput, event, getWindowID(app.window))
      of EVENT_WINDOW_MOUSE_ENTER:
        if event.window.windowID == getWindowID(app.window):
          cursorPointerEntered()
          discard applySdlEvent(uiInput, event, getWindowID(app.window))
      of EVENT_WINDOW_MOUSE_LEAVE:
        if event.window.windowID == getWindowID(app.window):
          cursorPointerLeft()
          discard applySdlEvent(uiInput, event, getWindowID(app.window))
      of EVENT_WINDOW_EXPOSED:
        if event.window.windowID == getWindowID(app.window):
          ui.gui.damageAll()
          ui.gui.requestFrame()
          changed = true
      of EVENT_WINDOW_RESIZED, EVENT_WINDOW_PIXEL_SIZE_CHANGED:
        if event.window.windowID == getWindowID(app.window):
          inc guiResizeEvents
          ui.gui.requestFrame()
          changed = true
      of EVENT_USER:
        if event.user.code == fdWakeCode:
          runReadyFds()
        # synthetic wake (file dialog done etc) - a frame is all it needs
        changed = true
      else:
        discard applySdlEvent(uiInput, event, getWindowID(app.window))
      if event.type == EVENT_TEXT_INPUT:
        freeSharedText(event.text.text)
        event.text.text = nil
    guiDiagnostics.finishDrain(getMonoTime().ticks - drainStart)
    let stageStart = getMonoTime().ticks
    if guiDirectWindow:
      let oldWindowSize = guiWindowSize
      refreshGuiWindowSize(artist)
      if guiWindowSize != oldWindowSize:
        guiResizedThisFrame = true
        guiLastLogicalChangeTicks = getMonoTime().ticks
        guiResizeInFlight = true
      try:
        let drawable = artist.drawableSize()
        if drawable.x > 0 and drawable.y > 0:
          guiDiagnostics.drawable = (int(drawable.x), int(drawable.y))
      except CatchableError:
        discard
    else:
      ui.ensureGuiCanvas(artist, app)
    let ensureDone = getMonoTime().ticks
    guiDiagnostics.ensureNs = ensureDone - stageStart
    var effectiveInput = uiInput
    let overlayChanged = ui.pollExternalOverlays(effectiveInput, parentPointerChanged)
    ui.routeInput(effectiveInput)
    syncCursor(ui)
    if guiDiagnostics.enabled():
      guiDiagnostics.stageEventNs = getMonoTime().ticks - stageStart
      guiDiagnostics.routeNs = getMonoTime().ticks - ensureDone
    if guiResizeInFlight and
        getMonoTime().ticks - guiLastLogicalChangeTicks > 120_000_000:
      guiResizeInFlight = false
    let now = getMonoTime().ticks
    let workWanted = ui.gui.frameWanted()
    guiForcePresent = guiPresentBlocked or guiResizedThisFrame or
      (guiResizeInFlight and guiLastPresentTicks > 0 and
        now - guiLastPresentTicks > 250_000_000)
    guiActive = changed or overlayChanged or workWanted or guiForcePresent
    ## During a resize drag, present at most once per display
    ## refresh (mailbox swapchain: stale presents are dropped by the
    ## compositor, so cadence is the only limiter) phase-locked to
    ## the last present. The old 2x-interval rule capped drag
    ## updates at refresh/2 - visibly steppy against the pointer.
    if guiActive and not overlayChanged and (guiResizeEvents > 0 or guiResizedThisFrame) and
        guiLastPresentTicks > 0:
      let now = getMonoTime().ticks
      let settled = now - guiLastLogicalChangeTicks > 120_000_000
      let heartbeat = now - guiLastPresentTicks > 250_000_000
      let tooSoon = now < guiLastPresentTicks + guiPresentIntervalNs
      if not settled and not heartbeat and tooSoon:
        guiActive = false
        guiSkipPresentUntil = guiLastPresentTicks + guiPresentIntervalNs
        inc guiDiagnostics.skippedSincePrint
    guiOverlayOnly = (guiDirectWindow or guiCanvas != nil) and ui.debugOverlayDue(now)
    guiExternalOnly = false
    ## Present-blocked retry: the frame is already built and painted
    ## into the canvas. Re-presenting it must not rebuild the whole
    ## tree on every 1ms poll while the swapchain refuses (post-
    ## resize acquire failures during a drag did exactly that).
    if not guiPresentBlocked or changed or overlayChanged or workWanted or
        guiWindowSize != guiBlockedBuiltSize:
      guiBlockedBuilt = false
    let retryPresent = guiPresentBlocked and guiBlockedBuilt
    if guiActive and not app.stopped and not retryPresent:
      root = WidgetNode()
      let beginStart = getMonoTime().ticks
      ui.beginWidgets(guiViewport(), guiViewport(), effectiveInput)
      guiBlockedBuilt = true
      guiBlockedBuiltSize = guiWindowSize
      if guiDiagnostics.enabled():
        guiDiagnostics.afterBeginTicks = getMonoTime().ticks
        guiDiagnostics.stageBeginNs = guiDiagnostics.afterBeginTicks - beginStart

  proc draw*(ui: var WidgetUi, artist: Artist2D) {.order: 100.} =
    if streamMode: return
    guiPaintedCanvas = false
    syncCursor(ui)
    let requested = ui.gui.takePresent()
    if not (requested or guiForcePresent or ui.gui.runtime.hasDamage() or
            artist.hasDrawWork()):
      guiActive = false
      guiExternalOnly = ui.externalOverlays.overlayActive
      return
    let bg = ui.theme.background
    let paintStart = getMonoTime().ticks
    let background = if bg.a >= 1: some(bg) else: none(chroma.Color)
    if guiDirectWindow:
      discard ui.gui.paintResolvedWindow(artist, background)
    else:
      guiPaintedCanvas = ui.gui.paintResolvedDamage(artist, guiCanvas, background)
    if guiDiagnostics.enabled(): guiDiagnostics.stagePaintNs = getMonoTime().ticks - paintStart
    if guiDirectWindow:
      ui.drawDebugOverlay(artist, guiViewport())
      printGuiTiming(artist, ui)
      guiResizedThisFrame = false
    elif guiCanvas != nil:
      presentGuiCanvas(artist, ui)
      printGuiTiming(artist, ui)
      ## "resized since last present" - must clear on every present,
      ## not only under timing diagnostics (printGuiTiming's reset),
      ## or the drag throttle sticks on for every later frame
      guiResizedThisFrame = false
    else:
      guiActive = false

  proc afterPresent*(app: Application, ui: var WidgetUi, artist: Artist2D) =
    ui.renderExternalOverlays(artist, app.window)

  proc unload*(ui: var WidgetUi, artist: Artist2D) {.order: 100.} =
    ui.externalOverlays.closeOverlays(artist)
