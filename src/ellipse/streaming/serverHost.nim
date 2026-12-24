import std/[math, monotimes, options]
import sdl3
import chroma
import vmath
import bumpy
import ./[protocol, inputWire]
import ./[pixelFrame, transport]
import ../drawing/artist2d
import ../ui/gui
import ../ui/runtime/interest
import ../ui/widgets/context
import ../ui/widgets/popups

export artist2d, gui, context, popups

type
  ViewportRequest = object
    w, h, scale: float32
    revision: uint32

  FrameJob = object
    generation: int
    seq: uint32
    cfg: ConfigureMsg
    rects: seq[DeviceRect]
    readback: PixelReadback

  StreamServerHost* = ref object
    socketPath: string
    listener: cint
    mutex: SdlMutex
    cond: SdlCondition
    stopFlag: bool
    fdReady: bool
    connFd: cint
    clientConnected: bool
    connGen: int
    inputQueue: seq[InputMsg]
    editorCmdQueue: seq[EditorCmdMsg]
    viewportReq: Option[ViewportRequest]
    viewportRevision: uint32
    focusState: FocusMsg
    focusDirty: bool
    quitFlag: bool
    lastAckSeq: uint32
    controlQueue: seq[seq[byte]]
    cursorSlot: seq[byte]
    frameJob: Option[FrameJob]
    outstanding: seq[uint32]
    readerThread: Thread[StreamServerHost]
    writerThread: Thread[StreamServerHost]

  StreamPresenter* = ref object
    host*: StreamServerHost
    title*: string
    canvas*: Canvas
    canvasW*, canvasH*: int
    logicalW*, logicalH*: float32
    pixelScale*: float32
    frameSeq*: uint32
    pendingRects*: seq[DeviceRect]
    viewportRevision: uint32
    viewportReady, frameReady, configureDirty, snapshot: bool
    canvasCapacity: Vec2
    seenGen*: int
    lastPointer*: Vec2
    lastCursorKind*: int
    lastCursorVisible*: bool
    focus*: FocusMsg

proc lockHost(h: StreamServerHost) {.inline.} =
  lockMutex(h.mutex)

proc unlockHost(h: StreamServerHost) {.inline.} =
  unlockMutex(h.mutex)

proc signalHost(h: StreamServerHost) {.inline.} =
  # The widget loop and the writer share this condition with different predicates.
  broadcastCondition(h.cond)

proc signalFdReady*(context: pointer) {.gcsafe, raises: [].} =
  let h {.cursor.} = cast[StreamServerHost](context)
  lockHost(h)
  h.fdReady = true
  signalHost(h)
  unlockHost(h)

proc stoppedFlag(h: StreamServerHost): bool =
  lockMutex(h.mutex)
  result = h.stopFlag
  unlockMutex(h.mutex)

proc rectArea(r: DeviceRect): uint64 {.inline.} =
  uint64(r.w) * uint64(r.h)

proc rectUnionBox(a, b: DeviceRect): DeviceRect =
  let x0 = min(a.x, b.x)
  let y0 = min(a.y, b.y)
  let x1 = max(a.x + a.w, b.x + b.w)
  let y1 = max(a.y + a.h, b.y + b.h)
  DeviceRect(x: x0, y: y0, w: x1 - x0, h: y1 - y0)

proc mergeDeviceRects*(rects: seq[DeviceRect]): seq[DeviceRect] =
  result = rects
  while result.len > 12:
    var best = (0, 1)
    var bestGrowth = high(int64)
    for i in 0 ..< result.len:
      for j in i + 1 ..< result.len:
        let joined = rectUnionBox(result[i], result[j])
        let growth = int64(rectArea(joined)) -
          int64(rectArea(result[i])) - int64(rectArea(result[j]))
        if growth < bestGrowth:
          bestGrowth = growth
          best = (i, j)
    result[best[0]] = rectUnionBox(result[best[0]], result[best[1]])
    result.delete(best[1])

proc unionRects*(a, b: seq[DeviceRect]): seq[DeviceRect] =
  result = mergeDeviceRects(a & b)

proc handleClientMessage(h: StreamServerHost; msg: WireMessage) =
  case msg.kind
  of Viewport:
    let v = decodeViewport(msg.payload)
    lockHost(h)
    if msg.seq > h.viewportRevision:
      h.viewportRevision = msg.seq
      h.viewportReq = some(ViewportRequest(w: v.w, h: v.h, scale: v.scale,
        revision: msg.seq))
      signalHost(h)
    unlockHost(h)
  of Input:
    let decoded = decodeInput(msg.payload)
    lockHost(h)
    h.inputQueue.add decoded
    signalHost(h)
    unlockHost(h)
  of Focus:
    let decoded = decodeFocus(msg.payload)
    lockHost(h)
    h.focusState = decoded
    h.focusDirty = true
    signalHost(h)
    unlockHost(h)
  of Quit:
    lockHost(h)
    h.quitFlag = true
    signalHost(h)
    unlockHost(h)
  of Ack:
    lockHost(h)
    let valid = h.outstanding.len > 0 and h.outstanding[0] == msg.seq
    if valid:
      h.lastAckSeq = msg.seq
      h.outstanding.delete(0)
      signalHost(h)
    unlockHost(h)
    if not valid: raise newException(StreamError, "unexpected stream frame acknowledgement")
  of Hello:
    discard decodeHello(msg.payload)
  of EditorCmd:
    let decoded = decodeEditorCmd(msg.payload)
    lockHost(h)
    h.editorCmdQueue.add decoded
    signalHost(h)
    unlockHost(h)
  else:
    discard

proc readerLoop(h: StreamServerHost) {.thread.} =
  while not stoppedFlag(h):
    var fd: cint = -1
    try:
      fd = acceptClient(h.listener, 200)
      if fd < 0: continue
      setNonBlocking(fd)
    except CatchableError as e:
      closeFd(fd)
      stderr.writeLine("ellipse-stream: accept: ", e.msg)
      continue
    lockHost(h)
    if h.stopFlag:
      unlockHost(h)
      closeFd(fd)
      break
    h.connFd = fd
    h.clientConnected = true
    inc h.connGen
    signalHost(h)
    unlockHost(h)
    var decoder = FrameDecoder()
    try:
      while true:
        case tryRecv(fd, decoder)
        of Data:
          while true:
            let msg = decoder.tryTake()
            if msg.isNone: break
            handleClientMessage(h, msg.get)
        of Eagain:
          discard pollFd(fd, PollIn, -1)
        of Eof:
          break
    except CatchableError as e:
      stderr.writeLine("ellipse-stream: client error: ", e.msg)
    shutdownFd(fd)
    lockHost(h)
    h.connFd = -1
    h.clientConnected = false
    h.controlQueue.setLen(0)
    h.cursorSlot.setLen(0)
    h.outstanding.setLen(0)
    h.inputQueue.setLen(0)
    h.editorCmdQueue.setLen(0)
    h.viewportReq.reset()
    h.viewportRevision = 0
    h.focusState = FocusMsg()
    h.focusDirty = true
    signalHost(h)
    unlockHost(h)
    closeFd(fd)

proc flushControls(h: StreamServerHost; fd: cint; generation: int): bool =
  var controls: seq[seq[byte]]
  lockHost(h)
  let current = h.clientConnected and h.connGen == generation
  if current:
    controls = move(h.controlQueue)
    if h.cursorSlot.len > 0: controls.add move(h.cursorSlot)
  unlockHost(h)
  if not current: return false
  for bytes in controls:
    if not sendAllBlocking(fd, bytes): return false
  true

proc sendJob(h: StreamServerHost; fd: cint; job: var FrameJob;
             baseline: var PixelPlane; last: var ConfigureMsg; lastSeq: var uint32): bool =
  let pixels = job.readback.finish()
  if not h.flushControls(fd, job.generation): return false
  if not job.cfg.full:
    job.cfg.baseline = lastSeq
  let overlapW = if job.cfg.full: 0 else: min(baseline.width, int(job.cfg.canvasW))
  let overlapH = if job.cfg.full: 0 else: min(baseline.height, int(job.cfg.canvasH))
  baseline.setExtent(int(job.cfg.canvasW), int(job.cfg.canvasH))
  var rects: seq[DeviceRect]
  var changed: seq[byte]
  var started = false
  template flushChunk() =
    if not started:
      if not sendAllBlocking(fd, encodeMessage(MessageKind.Configure, job.seq,
          encodeConfigure(job.cfg))): return false
      started = true
    if changed.len > 0:
      if not h.flushControls(fd, job.generation): return false
      if not sendAllBlocking(fd, encodeFrameMessage(job.seq, rects, changed)): return false
      changed.setLen(0)
      rects.setLen(0)
  for (rect, offset) in baseline.changedRuns(job.rects, pixels, overlapW, overlapH):
    let bytes = int(rect.w) * 4
    if changed.len + bytes > FrameChunkBytes or rects.len >= FrameChunkRects:
      flushChunk()
    let merged = rects.len > 0 and rects[^1].x == rect.x and rects[^1].w == rect.w and
      rects[^1].y + rects[^1].h == rect.y
    if merged: inc rects[^1].h
    else: rects.add rect
    let start = changed.len
    changed.setLen(start + bytes)
    copyMem(addr changed[start], unsafeAddr pixels[offset], bytes)
  if not started and changed.len == 0 and not job.cfg.full and
      last.revision == job.cfg.revision:
    # No pixel or viewport changes. Retire the reservation locally.
    lockHost(h)
    if h.connGen == job.generation:
      let i = h.outstanding.find(job.seq)
      if i >= 0: h.outstanding.delete(i)
      signalHost(h)
    unlockHost(h)
    return true
  flushChunk()
  if not sendAllBlocking(fd, encodeMessage(MessageKind.FrameEnd, job.seq, [])): return false
  last = job.cfg
  lastSeq = job.seq
  true

proc writerLoop(h: StreamServerHost) {.thread.} =
  var generation = -1
  var baseline: PixelPlane
  var last: ConfigureMsg
  var lastSeq: uint32
  while true:
    var job: Option[FrameJob]
    var fd: cint = -1
    lockHost(h)
    while not h.stopFlag and h.frameJob.isNone and h.controlQueue.len == 0 and
        h.cursorSlot.len == 0:
      waitCondition(h.cond, h.mutex)
    if h.stopFlag:
      job = move(h.frameJob)
      h.frameJob.reset()
      unlockHost(h)
      if job.isSome: job.get.readback.close()
      break
    let current = h.connGen
    if h.frameJob.isSome:
      job = move(h.frameJob)
      h.frameJob.reset()
      signalHost(h)
    try:
      if h.connFd >= 0: fd = duplicateFd(h.connFd)
    except CatchableError as e:
      stderr.writeLine("ellipse-stream: duplicate: ", e.msg)
      shutdownFd(h.connFd)
    unlockHost(h)
    if generation != current:
      baseline = PixelPlane()
      last = ConfigureMsg()
      generation = current
    try:
      if fd >= 0:
        if not h.flushControls(fd, generation):
          shutdownFd(fd)
        elif job.isSome and job.get.generation == generation:
          if not h.sendJob(fd, job.get, baseline, last, lastSeq): shutdownFd(fd)
    except CatchableError as e:
      stderr.writeLine("ellipse-stream: send: ", e.msg)
      shutdownFd(fd)
    finally:
      if job.isSome: job.get.readback.close()
      closeFd(fd)

proc newStreamServerHost*(socketPath: string): StreamServerHost =
  result = StreamServerHost(
    socketPath: socketPath,
    listener: bindServer(socketPath),
    mutex: createMutex(),
    cond: createCondition(),
    connFd: -1)
  createThread(result.readerThread, readerLoop, result)
  createThread(result.writerThread, writerLoop, result)

proc close*(h: StreamServerHost) =
  if h == nil or h.mutex == nil: return
  lockHost(h)
  h.stopFlag = true
  signalHost(h)
  shutdownFd(h.connFd)
  unlockHost(h)
  joinThread(h.readerThread)
  joinThread(h.writerThread)
  closeFd(h.listener)
  removeSocket(h.socketPath)
  if h.mutex != nil: destroyMutex(h.mutex)
  if h.cond != nil: destroyCondition(h.cond)
  h.mutex = nil
  h.cond = nil

proc clientConnected*(h: StreamServerHost): bool =
  lockHost(h)
  result = h.clientConnected
  unlockHost(h)

proc connGeneration*(h: StreamServerHost): int =
  lockHost(h)
  result = h.connGen
  unlockHost(h)

proc quitRequested*(h: StreamServerHost): bool =
  lockHost(h)
  result = h.quitFlag
  unlockHost(h)

proc lastAck*(h: StreamServerHost): uint32 =
  lockHost(h)
  result = h.lastAckSeq
  unlockHost(h)

proc unacknowledgedFrames*(h: StreamServerHost): int =
  lockHost(h)
  result = h.outstanding.len
  unlockHost(h)

proc canSendLocked(h: StreamServerHost): bool {.inline.} =
  h.clientConnected and h.frameJob.isNone and h.outstanding.len < 2

proc hasWorkLocked(h: StreamServerHost; seenGeneration: int; wantSend: bool): bool {.inline.} =
  h.inputQueue.len > 0 or h.editorCmdQueue.len > 0 or
    (h.viewportReq.isSome and h.canSendLocked()) or h.quitFlag or h.focusDirty or h.fdReady or
    (seenGeneration >= 0 and h.connGen != seenGeneration) or
    (wantSend and h.canSendLocked())

proc waitForWork*(h: StreamServerHost; timeoutMs: int; seenGeneration = -1;
                  wantSend = false): bool =
  lockHost(h)
  defer: unlockHost(h)
  if timeoutMs >= 0:
    let deadline = getMonoTime().ticks + int64(timeoutMs) * 1_000_000
    while not h.hasWorkLocked(seenGeneration, wantSend) and not h.stopFlag:
      let remaining = deadline - getMonoTime().ticks
      if remaining <= 0: break
      let waitMs = cint(min(remaining div 1_000_000 + 1, int64(high(cint))))
      discard waitConditionTimeout(h.cond, h.mutex, waitMs)
  else:
    while not h.hasWorkLocked(seenGeneration, wantSend) and not h.stopFlag:
      waitCondition(h.cond, h.mutex)
  result = h.hasWorkLocked(seenGeneration, wantSend)
  h.fdReady = false

proc queueControl*(h: StreamServerHost; framed: sink seq[byte]) =
  lockHost(h)
  if h.clientConnected:
    h.controlQueue.add framed
    signalHost(h)
  unlockHost(h)

proc takeViewport(h: StreamServerHost): Option[ViewportRequest] =
  lockHost(h)
  if h.canSendLocked():
    result = move(h.viewportReq)
    h.viewportReq.reset()
  unlockHost(h)

proc takeInput*(h: StreamServerHost; into: var WidgetInput): bool =
  var drained: seq[InputMsg]
  lockHost(h)
  drained = h.inputQueue
  h.inputQueue.setLen(0)
  unlockHost(h)
  if drained.len == 0: return false
  result = true
  for batch in drained: into.mergeInput(batch)

proc takeEditorCmds*(h: StreamServerHost): seq[EditorCmdMsg] =
  lockHost(h)
  result = h.editorCmdQueue
  h.editorCmdQueue.setLen(0)
  unlockHost(h)

proc queueEditorState*(h: StreamServerHost; msg: EditorStateMsg) =
  h.queueControl(encodeMessage(MessageKind.EditorState, 0, encodeEditorState(msg)))

proc takeFocus*(h: StreamServerHost): tuple[msg: FocusMsg, dirty: bool] =
  lockHost(h)
  result = (h.focusState, h.focusDirty)
  h.focusDirty = false
  unlockHost(h)

proc newStreamPresenter*(host: StreamServerHost; logical: Vec2;
                         pixelScale = 1'f32; title = ""): StreamPresenter =
  StreamPresenter(
    host: host, title: title,
    logicalW: logical.x, logicalH: logical.y, pixelScale: pixelScale,
    lastCursorKind: -1,
    focus: FocusMsg(windowFocused: true))

proc canvasPixelSize(p: StreamPresenter): tuple[w, h: int] =
  (max(1, int(ceil(p.logicalW * p.pixelScale))),
    max(1, int(ceil(p.logicalH * p.pixelScale))))

proc fullRect(p: StreamPresenter): DeviceRect {.inline.} =
  DeviceRect(w: uint32(p.canvasW), h: uint32(p.canvasH))

proc ensureCanvas*(p: StreamPresenter; artist: Artist2D; ui: var WidgetUi) =
  let needed = canvasPixelSize(p)
  if p.canvas == nil or needed.w > int(p.canvasCapacity.x) or
      needed.h > int(p.canvasCapacity.y):
    let w = max(int(p.canvasCapacity.x), ((needed.w * 5 div 4 + 255) div 256) * 256)
    let h = max(int(p.canvasCapacity.y), ((needed.h * 5 div 4 + 255) div 256) * 256)
    if p.canvas == nil: p.canvas = artist.createCanvas(w, h, Nearest)
    else: artist.resize(p.canvas, w, h)
    p.canvasCapacity = vec2(float32(w), float32(h))
    ui.gui.damageAll()
    ui.gui.requestFrame()
  if ui.gui.runtime.canvasScale != p.pixelScale:
    ui.gui.runtime.canvasScale = p.pixelScale
    ui.gui.damageAll()
    ui.gui.requestFrame()
  # Include the physical edge even when it rounds beyond the logical strip.
  if needed.w > p.canvasW and p.canvasH > 0:
    ui.gui.runtime.damageViewportStrip(rect(float32(p.canvasW) / p.pixelScale, 0,
      float32(needed.w - p.canvasW) / p.pixelScale, p.logicalH))
    p.pendingRects = unionRects(p.pendingRects, @[DeviceRect(x: uint32(p.canvasW),
      w: uint32(needed.w - p.canvasW), h: uint32(needed.h))])
  if needed.h > p.canvasH and p.canvasW > 0:
    ui.gui.runtime.damageViewportStrip(rect(0, float32(p.canvasH) / p.pixelScale,
      p.logicalW, float32(needed.h - p.canvasH) / p.pixelScale))
    p.pendingRects = unionRects(p.pendingRects, @[DeviceRect(y: uint32(p.canvasH),
      w: uint32(needed.w), h: uint32(needed.h - p.canvasH))])
  p.canvasW = needed.w
  p.canvasH = needed.h

proc drainMessages*(p: StreamPresenter; artist: Artist2D;
                    ui: var WidgetUi; input: var WidgetInput): bool =
  input.pressed = none(Vec2)
  input.pointerReleased = none(Vec2)
  input.pressedButton = PointerButton.None
  input.releasedButton = PointerButton.None
  input.wheel = vec2(0, 0)
  input.keys.setLen(0)
  input.released.setLen(0)
  let gen = p.host.connGeneration()
  if gen != p.seenGen:
    p.seenGen = gen
    p.viewportReady = false
    p.snapshot = true
    p.lastCursorKind = -1
    p.pendingRects.setLen(0)
    p.host.queueControl(encodeMessage(MessageKind.Hello, 0, encodeHello(p.title)))
  let viewport = p.host.takeViewport()
  if viewport.isSome:
    let v = viewport.get
    p.logicalW = v.w
    p.logicalH = v.h
    p.pixelScale = v.scale
    p.viewportRevision = v.revision
    p.viewportReady = true
    p.configureDirty = true
    p.frameReady = false
    result = true
    ui.gui.requestFrame()
  discard p.host.takeInput(input)
  p.lastPointer = input.pointer
  let focus = p.host.takeFocus()
  if focus.dirty:
    p.focus = focus.msg
    input.pointerOutside = not p.focus.pointerInside
  if not p.focus.windowFocused:
    input.held = false
    input.middleHeld = false
  if p.host.quitRequested():
    result = true

proc toDeviceRects(p: StreamPresenter; logical: seq[bumpy.Rect];
                   full: bool): seq[DeviceRect] =
  if full:
    return @[p.fullRect()]
  result = @[]
  for r in logical:
    let x0 = clamp(int(floor(r.x * p.pixelScale)), 0, p.canvasW)
    let y0 = clamp(int(floor(r.y * p.pixelScale)), 0, p.canvasH)
    let x1 = clamp(int(ceil((r.x + r.w) * p.pixelScale)), 0, p.canvasW)
    let y1 = clamp(int(ceil((r.y + r.h) * p.pixelScale)), 0, p.canvasH)
    if x1 > x0 and y1 > y0:
      result.add DeviceRect(x: uint32(x0), y: uint32(y0),
        w: uint32(x1 - x0), h: uint32(y1 - y0))
  result = mergeDeviceRects(result)

proc currentCursor(p: StreamPresenter; ui: var WidgetUi): CursorKind =
  let held = ui.dragCursorHeld()
  if held.isSome: result = held.get
  else: result = ui.gui.runtime.cursorAt(p.lastPointer)

proc syncStreamCursor*(p: StreamPresenter; ui: var WidgetUi) =
  let cursor = p.currentCursor(ui)
  let visible = p.focus.pointerInside and p.focus.windowFocused
  if int(cursor) != p.lastCursorKind or visible != p.lastCursorVisible:
    p.lastCursorKind = int(cursor)
    p.lastCursorVisible = visible
    let h = p.host
    lockHost(h)
    if h.clientConnected:
      h.cursorSlot = encodeMessage(MessageKind.Cursor, 0, encodeCursor(uint8(cursor), visible))
      signalHost(h)
    unlockHost(h)

proc paintFrame*(p: StreamPresenter; ui: var WidgetUi; artist: Artist2D) =
  if p.canvas == nil: return
  let bg = ui.theme.background
  let background = if bg.a >= 1: some(bg) else: none(chroma.Color)
  discard ui.gui.paintResolvedDamage(artist, p.canvas, background)
  let rt = ui.gui.runtime
  let isFull = rt.lastDamageFull or rt.lastPaintFull or p.snapshot
  let rects = p.toDeviceRects(rt.lastDamage, isFull)
  if isFull: p.pendingRects = rects
  else: p.pendingRects = unionRects(p.pendingRects, rects)
  p.frameReady = true
  p.syncStreamCursor(ui)
  discard ui.gui.takePresent()

proc render*(p: StreamPresenter; ui: var WidgetUi; root: WidgetNode;
             artist: Artist2D) =
  if p.canvas == nil: return
  ui.buildWidgetPopups()
  ui.gui.resolveOnly(root)
  p.paintFrame(ui, artist)

proc wantsSend*(p: StreamPresenter): bool {.inline.} =
  p.viewportReady and p.frameReady and (p.configureDirty or p.pendingRects.len > 0)

proc sendPending*(p: StreamPresenter; artist: Artist2D) =
  if not p.wantsSend() or p.canvas == nil: return
  let h = p.host
  lockHost(h)
  let ready = h.connGen == p.seenGen and h.viewportRevision == p.viewportRevision and
    h.canSendLocked()
  unlockHost(h)
  if not ready: return
  var job = FrameJob(generation: p.seenGen, seq: p.frameSeq,
    cfg: ConfigureMsg(logicalW: p.logicalW, logicalH: p.logicalH, pixelScale: p.pixelScale,
      canvasW: uint32(p.canvasW), canvasH: uint32(p.canvasH), full: p.snapshot,
      revision: p.viewportRevision),
    rects: disjointRects(p.pendingRects, p.fullRect()))
  var readRects: seq[bumpy.Rect]
  for r in job.rects:
    readRects.add rect(float32(r.x), float32(r.y), float32(r.w), float32(r.h))
  job.readback = artist.readbackRects(p.canvas, readRects)
  lockHost(h)
  if h.connGen == p.seenGen and h.viewportRevision == p.viewportRevision and h.canSendLocked():
    h.outstanding.add job.seq
    h.frameJob = some(move(job))
    inc p.frameSeq
    p.pendingRects.setLen(0)
    p.configureDirty = false
    p.snapshot = false
    signalHost(h)
  unlockHost(h)
  job.readback.close()

proc pollFrame*(p: StreamPresenter; ui: var WidgetUi; artist: Artist2D;
                input: var WidgetInput; timeoutMs: cint): bool =
  if p.host.quitRequested(): return false
  var waitMs = int(timeoutMs)
  if ui.gui.frameWanted():
    waitMs = 0
  if waitMs != 0:
    let wake = ui.gui.nextWake()
    if wake.isSome:
      let remaining = int((wake.get - getMonoTime().ticks + 999_999) div 1_000_000)
      let capped = max(0, remaining)
      waitMs = if waitMs < 0: capped else: min(waitMs, capped)
  discard p.host.waitForWork(waitMs, p.seenGen, p.wantsSend())
  if p.host.quitRequested(): return false
  discard p.drainMessages(artist, ui, input)
  if p.host.quitRequested(): return false
  p.ensureCanvas(artist, ui)
  ui.routeInput(input)
  p.syncStreamCursor(ui)
  ui.beginWidgets(rect(0'f32, 0'f32, p.logicalW, p.logicalH),
    rect(0'f32, 0'f32, p.logicalW, p.logicalH), input)
  true

proc presentFrame*(p: StreamPresenter; ui: var WidgetUi; artist: Artist2D;
                   root: WidgetNode) =
  if p.canvas != nil:
    ui.buildWidgetPopups()
    ui.gui.resolveOnly(root)
  artist.beginFrame()
  try:
    p.paintFrame(ui, artist)
  except CatchableError:
    artist.cancelFrame()
    raise
  discard artist.endFrame()
  p.sendPending(artist)

proc viewportRect*(p: StreamPresenter): bumpy.Rect {.inline.} =
  rect(0'f32, 0'f32, p.logicalW, p.logicalH)
