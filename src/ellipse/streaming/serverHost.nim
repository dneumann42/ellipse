import std/[math, monotimes, options, os]
import sdl3
import chroma
import vmath
import bumpy
import ./codec
import ./protocol
import ./transport
import ../drawing/artist2d
import ../ui/gui
import ../ui/runtime/interest
import ../ui/widgets/context
import ../ui/widgets/popups
import ../ui/widgets/tooltip

export artist2d, gui, context, popups

type
  StreamServerHost* = ref object
    socketPath: string
    listener: cint
    mutex: SdlMutex
    cond: SdlCondition
    stopFlag: bool
    connFd: cint
    clientConnected: bool
    connGen: int
    inputQueue: seq[InputMsg]
    viewportReq: Option[tuple[w, h, scale: float32]]
    focusState: FocusMsg
    focusDirty: bool
    quitFlag: bool
    lastAckSeq: uint32
    controlQueue: seq[seq[byte]]
    frameSlot: seq[byte]
    frameRects: seq[DeviceRect]
    unsentRects: seq[DeviceRect]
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
    unsentRects*: seq[DeviceRect]
    forceFull*: bool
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
  signalCondition(h.cond)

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
    var bestGrowth = high(uint64)
    for i in 0 ..< result.len:
      for j in i + 1 ..< result.len:
        let joined = rectUnionBox(result[i], result[j])
        let growth = rectArea(joined) - rectArea(result[i]) - rectArea(result[j])
        if growth < bestGrowth:
          bestGrowth = growth
          best = (i, j)
    result[best[0]] = rectUnionBox(result[best[0]], result[best[1]])
    result.delete(best[1])

proc unionRects*(a, b: seq[DeviceRect]): seq[DeviceRect] =
  result = mergeDeviceRects(a & b)

proc handleClientMessage(h: StreamServerHost; msg: WireMessage) =
  case msg.kind
  of mkViewport:
    let v = decodeViewport(msg.payload)
    lockHost(h)
    h.viewportReq = some(v)
    signalHost(h)
    unlockHost(h)
  of mkInput:
    let decoded = decodeInput(msg.payload)
    lockHost(h)
    h.inputQueue.add decoded
    signalHost(h)
    unlockHost(h)
  of mkFocus:
    let decoded = decodeFocus(msg.payload)
    lockHost(h)
    h.focusState = decoded
    h.focusDirty = true
    signalHost(h)
    unlockHost(h)
  of mkQuit:
    lockHost(h)
    h.quitFlag = true
    signalHost(h)
    unlockHost(h)
  of mkAck:
    lockHost(h)
    h.lastAckSeq = msg.seq
    unlockHost(h)
  of mkHello:
    discard decodeHello(msg.payload)
  else:
    discard

proc readerLoop(h: StreamServerHost) {.thread.} =
  while not stoppedFlag(h):
    var fd: cint = -1
    try:
      fd = acceptClient(h.listener, 200)
    except CatchableError as e:
      stderr.writeLine("ellipse-stream: accept: ", e.msg)
      fd = -1
    if fd < 0: continue
    lockHost(h)
    h.connFd = fd
    h.clientConnected = true
    inc h.connGen
    signalHost(h)
    unlockHost(h)
    var decoder = FrameDecoder()
    var raw: seq[byte]
    var done = false
    while not done and not stoppedFlag(h):
      try:
        case tryRecv(fd, raw)
        of rrData:
          decoder.feed(raw)
          raw.setLen(0)
          while true:
            let msg = decoder.tryTake()
            if msg.isNone: break
            handleClientMessage(h, msg.get)
        of rrEagain:
          sleep(1)
        of rrEof:
          done = true
      except CatchableError as e:
        stderr.writeLine("ellipse-stream: client error: ", e.msg)
        done = true
    lockHost(h)
    if h.connFd == fd:
      h.connFd = -1
      h.clientConnected = false
    h.controlQueue.setLen(0)
    if h.frameRects.len > 0:
      h.unsentRects = unionRects(h.unsentRects, h.frameRects)
      h.frameRects.setLen(0)
      h.frameSlot.setLen(0)
    signalHost(h)
    unlockHost(h)
    shutdownFd(fd)
    closeFd(fd)

proc writerLoop(h: StreamServerHost) {.thread.} =
  var localBytes: seq[byte]
  var localRects: seq[DeviceRect]
  var isFrame = false
  while true:
    lockHost(h)
    while not h.stopFlag and h.controlQueue.len == 0 and
        (h.connFd < 0 or h.frameSlot.len == 0):
      discard waitConditionTimeout(h.cond, h.mutex, 100)
    if h.stopFlag:
      unlockHost(h)
      break
    let fd = h.connFd
    isFrame = false
    if h.controlQueue.len > 0:
      localBytes = h.controlQueue[0]
      h.controlQueue.delete(0)
      localRects.setLen(0)
    elif fd >= 0 and h.frameSlot.len > 0:
      localBytes = h.frameSlot
      h.frameSlot.setLen(0)
      localRects = h.frameRects
      h.frameRects.setLen(0)
      isFrame = true
    else:
      unlockHost(h)
      continue
    unlockHost(h)
    if fd < 0:
      if isFrame and localRects.len > 0:
        lockHost(h)
        h.unsentRects = unionRects(h.unsentRects, localRects)
        unlockHost(h)
      localBytes.setLen(0)
      localRects.setLen(0)
      continue
    var ok = false
    try:
      ok = sendAllBlocking(fd, localBytes)
    except CatchableError as e:
      stderr.writeLine("ellipse-stream: send: ", e.msg)
      ok = false
    if not ok and isFrame and localRects.len > 0:
      lockHost(h)
      h.unsentRects = unionRects(h.unsentRects, localRects)
      signalHost(h)
      unlockHost(h)
    localBytes.setLen(0)
    localRects.setLen(0)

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
  if h == nil: return
  lockHost(h)
  h.stopFlag = true
  signalHost(h)
  let fd = h.connFd
  unlockHost(h)
  if fd >= 0: shutdownFd(fd)
  joinThread(h.readerThread)
  joinThread(h.writerThread)
  if fd >= 0: closeFd(fd)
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

proc hasWorkLocked(h: StreamServerHost): bool {.inline.} =
  h.inputQueue.len > 0 or h.viewportReq.isSome or h.quitFlag or h.focusDirty

proc waitForWork*(h: StreamServerHost; timeoutMs: int): bool =
  lockHost(h)
  result = false
  if timeoutMs >= 0:
    let deadline = getMonoTime().ticks + int64(timeoutMs) * 1_000_000
    while not hasWorkLocked(h) and not h.stopFlag:
      let remaining = deadline - getMonoTime().ticks
      if remaining <= 0: break
      let waitMs = cint(min(remaining div 1_000_000 + 1, int64(high(cint))))
      discard waitConditionTimeout(h.cond, h.mutex, waitMs)
  else:
    while not hasWorkLocked(h) and not h.stopFlag:
      discard waitConditionTimeout(h.cond, h.mutex, 100)
  result = hasWorkLocked(h)
  unlockHost(h)

proc queueControl*(h: StreamServerHost; framed: seq[byte]) =
  lockHost(h)
  h.controlQueue.add framed
  signalHost(h)
  unlockHost(h)

proc queueFrame*(h: StreamServerHost; framed: seq[byte]; rects: seq[DeviceRect]) =
  lockHost(h)
  if h.frameSlot.len > 0 and h.frameRects.len > 0:
    h.unsentRects = unionRects(h.unsentRects, h.frameRects)
  h.frameSlot = framed
  h.frameRects = mergeDeviceRects(rects)
  signalHost(h)
  unlockHost(h)

proc drainUnsent*(h: StreamServerHost): seq[DeviceRect] =
  lockHost(h)
  result = h.unsentRects
  h.unsentRects.setLen(0)
  unlockHost(h)

proc takeViewport*(h: StreamServerHost): Option[tuple[w, h, scale: float32]] =
  lockHost(h)
  result = h.viewportReq
  h.viewportReq = none(tuple[w, h, scale: float32])
  unlockHost(h)

proc keyFromWire(wire: KeyMsg): KeyEvent =
  result = KeyEvent(
    kind: (if wire.kind <= uint8(ord(KeyEventKind.Insert)): KeyEventKind(wire.kind) else: None),
    shift: wire.shift, ctrl: wire.ctrl, alt: wire.alt,
    ch: (if wire.ch >= 0 and wire.ch <= 255: char(wire.ch) else: '\0'),
    text: wire.text)

proc buttonFromWire(wire: uint8): PointerButton {.inline.} =
  if wire <= uint8(ord(pbOther)): PointerButton(wire) else: pbNone

proc takeInput*(h: StreamServerHost; into: var WidgetInput): bool =
  var drained: seq[InputMsg]
  lockHost(h)
  drained = h.inputQueue
  h.inputQueue.setLen(0)
  unlockHost(h)
  if drained.len == 0: return false
  result = true
  for batch in drained:
    into.pointer = vec2(batch.pointerX, batch.pointerY)
    if batch.hasPressed:
      into.pressed = some(vec2(batch.pressedX, batch.pressedY))
      into.pressedButton = buttonFromWire(batch.pressedButton)
    elif batch.pressedButton != 0 and into.pressedButton == pbNone:
      into.pressedButton = buttonFromWire(batch.pressedButton)
    if batch.hasReleased:
      into.pointerReleased = some(vec2(batch.releasedX, batch.releasedY))
      into.releasedButton = buttonFromWire(batch.releasedButton)
    elif batch.releasedButton != 0 and into.releasedButton == pbNone:
      into.releasedButton = buttonFromWire(batch.releasedButton)
    into.held = batch.held
    into.middleHeld = batch.middleHeld
    into.wheel += vec2(batch.wheelX, batch.wheelY)
    for wire in batch.keys: into.keys.add keyFromWire(wire)
    for wire in batch.released: into.released.add keyFromWire(wire)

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

proc ensureCanvas*(p: StreamPresenter; artist: Artist2D; ui: var WidgetUi) =
  let needed = canvasPixelSize(p)
  if p.canvas == nil:
    p.canvas = artist.createCanvas(needed.w, needed.h, Nearest)
    ui.gui.damageAll()
    ui.gui.requestFrame()
  elif needed.w != p.canvasW or needed.h != p.canvasH:
    artist.resize(p.canvas, needed.w, needed.h)
    ui.gui.damageAll()
    ui.gui.requestFrame()
  p.canvasW = needed.w
  p.canvasH = needed.h
  ui.gui.runtime.canvasScale = p.pixelScale

proc fullRect(p: StreamPresenter): DeviceRect {.inline.} =
  DeviceRect(x: 0, y: 0, w: uint32(max(0, p.canvasW)), h: uint32(max(0, p.canvasH)))

proc drainMessages*(p: StreamPresenter; artist: Artist2D;
                    ui: var WidgetUi; input: var WidgetInput): bool =
  input.pressed = none(Vec2)
  input.pointerReleased = none(Vec2)
  input.pressedButton = pbNone
  input.releasedButton = pbNone
  input.wheel = vec2(0, 0)
  input.keys.setLen(0)
  input.released.setLen(0)
  let gen = p.host.connGeneration()
  if gen != p.seenGen:
    p.seenGen = gen
    if p.host.clientConnected():
      p.forceFull = true
      result = true
      ui.gui.requestFrame()
      let size = canvasPixelSize(p)
      p.host.queueControl(encodeMessage(mkHello, 0, encodeHello(p.title)))
      p.host.queueControl(encodeMessage(mkConfigure, 0, encodeConfigure(ConfigureMsg(
        logicalW: p.logicalW, logicalH: p.logicalH, pixelScale: p.pixelScale,
        canvasW: uint32(size.w), canvasH: uint32(size.h), full: true))))
  let viewport = p.host.takeViewport()
  if viewport.isSome:
    let v = viewport.get
    if v.w > 0 and v.h > 0 and v.scale > 0 and
        (abs(v.w - p.logicalW) > 0.01'f32 or abs(v.h - p.logicalH) > 0.01'f32 or
          abs(v.scale - p.pixelScale) > 0.001'f32):
      p.logicalW = v.w
      p.logicalH = v.h
      p.pixelScale = v.scale
      p.pendingRects.setLen(0)
      result = true
      ui.gui.damageAll()
      ui.gui.requestFrame()
      p.forceFull = true
      let size = canvasPixelSize(p)
      if p.host.clientConnected():
        p.host.queueControl(encodeMessage(mkConfigure, 0, encodeConfigure(ConfigureMsg(
          logicalW: p.logicalW, logicalH: p.logicalH, pixelScale: p.pixelScale,
          canvasW: uint32(size.w), canvasH: uint32(size.h), full: true))))
    p.ensureCanvas(artist, ui)
  if p.host.takeInput(input):
    result = true
  p.lastPointer = input.pointer
  let focus = p.host.takeFocus()
  if focus.dirty:
    p.focus = focus.msg
    result = true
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

proc render*(p: StreamPresenter; ui: var WidgetUi; root: WidgetNode;
             artist: Artist2D) =
  if p.canvas == nil: return
  if ui.messages.len > 0 or ui.toasts.len > 0 or ui.hasTooltips():
    discard ui.gui.build:
      PopupLayer(ui)
  let bg = ui.theme.background
  let background = if bg.a >= 1: some(bg) else: none(chroma.Color)
  discard ui.gui.renderDamage(artist, p.canvas, root, background)
  let rt = ui.gui.runtime
  let isFull = rt.lastDamageFull or rt.lastPaintFull or p.forceFull
  var rects = p.toDeviceRects(rt.lastDamage, isFull)
  rects = unionRects(rects, p.unsentRects)
  rects = unionRects(rects, p.host.drainUnsent())
  p.unsentRects.setLen(0)
  if isFull:
    rects = @[p.fullRect()]
  p.pendingRects = rects
  p.forceFull = false
  let cursor = p.currentCursor(ui)
  let visible = p.focus.pointerInside and p.focus.windowFocused
  if int(cursor) != p.lastCursorKind or visible != p.lastCursorVisible:
    p.lastCursorKind = int(cursor)
    p.lastCursorVisible = visible
    p.host.queueControl(encodeMessage(mkCursor, 0,
      encodeCursor(uint8(cursor), visible)))
  discard ui.gui.takePresent()

proc sendPending*(p: StreamPresenter; artist: Artist2D) =
  if p.pendingRects.len == 0 or p.canvas == nil: return
  if not p.host.clientConnected():
    p.unsentRects = unionRects(p.unsentRects, p.pendingRects)
    p.pendingRects.setLen(0)
    return
  let pixels = artist.readPixels(p.canvas)
  let stride = p.canvasW
  var packed: seq[byte]
  for rect in p.pendingRects:
    let rw = int(rect.w)
    let rh = int(rect.h)
    for row in 0 ..< rh:
      let base = (int(rect.y) + row) * stride + int(rect.x)
      for col in 0 ..< rw:
        let px = pixels[base + col]
        packed.add [px.r, px.g, px.b, px.a]
  let (codec, data) = encodePixels(packed)
  let framed = encodeMessage(mkFrame, p.frameSeq,
    encodeFramePayload(codec, p.pendingRects, data))
  p.host.queueFrame(framed, p.pendingRects)
  inc p.frameSeq
  p.pendingRects.setLen(0)

proc pollFrame*(p: StreamPresenter; ui: var WidgetUi; artist: Artist2D;
                input: var WidgetInput; timeoutMs: cint): bool =
  if p.host.quitRequested(): return false
  var waitMs = int(timeoutMs)
  if ui.gui.frameWanted():
    waitMs = 0
  if waitMs != 0:
    let wake = ui.gui.nextWake()
    if wake.isSome:
      let remaining = int((wake.get - getMonoTime().ticks) div 1_000_000)
      let capped = max(0, remaining)
      waitMs = if waitMs < 0: capped else: min(waitMs, capped)
  discard p.host.waitForWork(waitMs)
  if p.host.quitRequested(): return false
  discard p.drainMessages(artist, ui, input)
  if p.host.quitRequested(): return false
  p.ensureCanvas(artist, ui)
  ui.routeInput(input)
  ui.beginWidgets(rect(0'f32, 0'f32, p.logicalW, p.logicalH),
    rect(0'f32, 0'f32, p.logicalW, p.logicalH), input)
  true

proc presentFrame*(p: StreamPresenter; ui: var WidgetUi; artist: Artist2D;
                   root: WidgetNode) =
  artist.beginFrame()
  try:
    p.render(ui, root, artist)
  except CatchableError:
    artist.cancelFrame()
    raise
  discard artist.endFrame()
  p.sendPending(artist)

proc viewportRect*(p: StreamPresenter): bumpy.Rect {.inline.} =
  rect(0'f32, 0'f32, p.logicalW, p.logicalH)
