import std/[math, options]
import chroma
import vmath
import ./codec
import ./protocol
import ./transport
import ../drawing/artist2d
import ../platform/fdwatch
import ../ui/watched
import ../ui/runtime/interest
import ../ui/widgets/context

export artist2d, watched

type
  RemoteSession* = ref object
    path*: string
    fd*: cint
    decoder: FrameDecoder
    artist: Artist2D
    mirror: Texture2D
    mirrorPixels: seq[byte]
    canvasW*, canvasH*: int
    logicalW*, logicalH*: float32
    pixelScale*: float32
    hasConfigure*: bool
    frameWatched*: Watched[uint32]
    hasFrame*: bool
    appliedSeq*: uint32
    cursorKindInt*: int
    cursorVisible*: bool
    closed*: bool
    connected*: bool
    serverTitle*: string
    outQueue: seq[byte]
    outSent: int
    pendingFrame: Option[FrameMsg]
    lastViewportW*, lastViewportH*, lastViewportScale*: float32
    viewportSent*: bool
    frameCounter: uint32
    watchCb: FdCallback
    wakeProc*: proc() {.closure.}

proc keyToWire*(key: KeyEvent): KeyMsg =
  KeyMsg(kind: uint8(ord(key.kind)), shift: key.shift, ctrl: key.ctrl, alt: key.alt,
    ch: int32(key.ch), text: key.text)

proc inputToWire*(input: WidgetInput): InputMsg =
  result = InputMsg(
    pointerX: input.pointer.x, pointerY: input.pointer.y,
    pressedX: input.pressed.get(vec2(0, 0)).x,
    pressedY: input.pressed.get(vec2(0, 0)).y,
    hasPressed: input.pressed.isSome,
    releasedX: input.pointerReleased.get(vec2(0, 0)).x,
    releasedY: input.pointerReleased.get(vec2(0, 0)).y,
    hasReleased: input.pointerReleased.isSome,
    pressedButton: uint8(ord(input.pressedButton)),
    releasedButton: uint8(ord(input.releasedButton)),
    held: input.held, middleHeld: input.middleHeld,
    wheelX: input.wheel.x, wheelY: input.wheel.y)
  for key in input.keys: result.keys.add keyToWire(key)
  for key in input.released: result.released.add keyToWire(key)

proc cursor*(s: RemoteSession): CursorKind =
  if s.cursorKindInt >= 0 and s.cursorKindInt <= ord(ckWResize):
    result = CursorKind(s.cursorKindInt)
  else:
    result = ckDefault

proc frameSeq*(s: RemoteSession): uint32 {.inline.} =
  s.frameWatched.value

proc logicalSize*(s: RemoteSession): Vec2 {.inline.} =
  vec2(s.logicalW, s.logicalH)

proc mirrorTexture*(s: RemoteSession): Texture2D {.inline.} =
  s.mirror

proc canvasPixels*(s: RemoteSession): seq[byte] {.inline.} =
  s.mirrorPixels

proc flushOut(s: RemoteSession) =
  if s.fd < 0 or s.closed: return
  try:
    while s.outSent < s.outQueue.len:
      let before = s.outSent
      if not trySend(s.fd, s.outQueue, s.outSent):
        s.closed = true
        break
      if s.outSent == before: break
    if s.outSent >= s.outQueue.len:
      s.outQueue.setLen(0)
      s.outSent = 0
  except CatchableError as e:
    stderr.writeLine("ellipse-stream: client send: ", e.msg)
    s.closed = true

proc queueMessage(s: RemoteSession; framed: seq[byte]) =
  for b in framed: s.outQueue.add b
  flushOut(s)

proc sendViewport*(s: RemoteSession; logical: Vec2; pixelScale: float32) =
  if s.viewportSent and abs(logical.x - s.lastViewportW) < 0.01'f32 and
      abs(logical.y - s.lastViewportH) < 0.01'f32 and
      abs(pixelScale - s.lastViewportScale) < 0.001'f32:
    return
  s.viewportSent = true
  s.lastViewportW = logical.x
  s.lastViewportH = logical.y
  s.lastViewportScale = pixelScale
  s.queueMessage(encodeMessage(mkViewport, 0,
    encodeViewport(logical.x, logical.y, pixelScale)))

proc sendInput*(s: RemoteSession; msg: InputMsg) =
  s.queueMessage(encodeMessage(mkInput, 0, encodeInput(msg)))

proc sendFocus*(s: RemoteSession; msg: FocusMsg) =
  s.queueMessage(encodeMessage(mkFocus, 0, encodeFocus(msg)))

proc sendQuit*(s: RemoteSession; reason = "") =
  s.queueMessage(encodeMessage(mkQuit, 0, encodeText(reason)))

proc sendAckFor(s: RemoteSession; seq: uint32) =
  s.queueMessage(encodeMessage(mkAck, seq, []))

proc uploadRect(s: RemoteSession; rect: DeviceRect) =
  if s.artist == nil or s.mirror == nil: return
  let pixels = cast[ptr UncheckedArray[ColorRGBA]](unsafeAddr s.mirrorPixels[0])
  s.artist.updateTexture(s.mirror, (x: int(rect.x), y: int(rect.y),
    w: int(rect.w), h: int(rect.h)),
    pixels.toOpenArray(0, s.mirrorPixels.len div 4 - 1))

proc ensureMirror(s: RemoteSession) =
  if s.artist == nil or not s.hasConfigure: return
  if s.mirror != nil and s.canvasW > 0 and
      int(s.mirror.size.x) == s.canvasW and int(s.mirror.size.y) == s.canvasH:
    return
  if s.mirror != nil:
    s.artist.destroyTexture(s.mirror)
    s.mirror = nil
  s.mirrorPixels = newSeq[byte](s.canvasW * s.canvasH * 4)
  if s.canvasW > 0 and s.canvasH > 0:
    s.mirror = s.artist.createTexture(s.canvasW, s.canvasH, s.mirrorPixels, Nearest)

proc applyFrame(s: RemoteSession; frame: FrameMsg) =
  if s.hasFrame and frame.seq <= s.appliedSeq: return
  var expected = 0
  for rect in frame.rects:
    expected += int(rect.w) * int(rect.h) * 4
  var pixels: seq[byte]
  try:
    pixels = decodePixels(frame.codec, frame.pixels, expected)
  except CatchableError as e:
    stderr.writeLine("ellipse-stream: bad frame ", frame.seq, ": ", e.msg)
    return
  ensureMirror(s)
  var offset = 0
  for rect in frame.rects:
    let rw = int(rect.w)
    let rh = int(rect.h)
    for row in 0 ..< rh:
      let dst = ((int(rect.y) + row) * s.canvasW + int(rect.x)) * 4
      for i in 0 ..< rw * 4:
        s.mirrorPixels[dst + i] = pixels[offset + i]
      offset += rw * 4
    uploadRect(s, rect)
  s.hasFrame = true
  s.appliedSeq = frame.seq
  inc s.frameCounter
  s.frameWatched := s.frameCounter
  if s.wakeProc != nil: s.wakeProc()
  sendAckFor(s, frame.seq)

proc handleServerMessage(s: RemoteSession; msg: WireMessage) =
  case msg.kind
  of mkConfigure:
    let cfg = decodeConfigure(msg.payload)
    let oldW = s.canvasW
    let oldH = s.canvasH
    s.logicalW = cfg.logicalW
    s.logicalH = cfg.logicalH
    s.pixelScale = cfg.pixelScale
    s.canvasW = int(cfg.canvasW)
    s.canvasH = int(cfg.canvasH)
    s.hasConfigure = true
    if s.canvasW != oldW or s.canvasH != oldH:
      if s.mirror != nil and s.artist != nil:
        s.artist.destroyTexture(s.mirror)
      s.mirror = nil
      s.mirrorPixels = newSeq[byte](s.canvasW * s.canvasH * 4)
      s.hasFrame = false
      ensureMirror(s)
      if s.wakeProc != nil: s.wakeProc()
    elif s.mirror == nil:
      ensureMirror(s)
    if s.pendingFrame.isSome:
      let pending = s.pendingFrame.get
      s.pendingFrame = none(FrameMsg)
      applyFrame(s, pending)
  of mkFrame:
    let frame = decodeFramePayload(msg.seq, msg.payload)
    if s.hasConfigure:
      applyFrame(s, frame)
    else:
      s.pendingFrame = some(frame)
  of mkCursor:
    let decoded = decodeCursor(msg.payload)
    s.cursorKindInt = int(decoded.kind)
    s.cursorVisible = decoded.visible
  of mkHello:
    let hello = decodeHello(msg.payload)
    s.serverTitle = hello.title
  of mkBye:
    s.closed = true
  else:
    discard

proc drainSocket(s: RemoteSession) =
  if s.fd < 0 or s.closed: return
  var raw: seq[byte]
  while true:
    let outcome = tryRecv(s.fd, raw)
    case outcome
    of rrEagain:
      break
    of rrEof:
      s.closed = true
      s.connected = false
      break
    of rrData:
      s.decoder.feed(raw)
      raw.setLen(0)
      while true:
        var msg: Option[WireMessage]
        try:
          msg = s.decoder.tryTake()
        except CatchableError as e:
          stderr.writeLine("ellipse-stream: client decode: ", e.msg)
          s.closed = true
          break
        if msg.isNone: break
        try:
          handleServerMessage(s, msg.get)
        except CatchableError as e:
          stderr.writeLine("ellipse-stream: client message: ", e.msg)
          s.closed = true
          break
      if s.closed: break

proc poll*(s: RemoteSession; artist: Artist2D) =
  s.artist = artist
  drainSocket(s)
  ensureMirror(s)
  flushOut(s)

proc setArtist*(s: RemoteSession; artist: Artist2D) {.inline.} =
  s.artist = artist

proc dropConnection(s: RemoteSession) =
  if s.fd >= 0:
    unwatchFd(s.fd)
    shutdownFd(s.fd)
    closeFd(s.fd)
    s.fd = -1
  s.connected = false
  s.closed = true
  s.decoder = FrameDecoder()
  s.hasConfigure = false
  s.hasFrame = false
  s.appliedSeq = 0
  s.pendingFrame = none(FrameMsg)
  s.outQueue.setLen(0)
  s.outSent = 0
  s.viewportSent = false
  inc s.frameCounter
  s.frameWatched := s.frameCounter
  if s.wakeProc != nil: s.wakeProc()

proc tryReconnect*(s: RemoteSession): bool =
  if s.connected and not s.closed and s.fd >= 0: return true
  if s.fd >= 0: dropConnection(s)
  try:
    s.fd = connectClient(s.path)
  except CatchableError:
    s.fd = -1
    s.connected = false
    s.closed = true
    return false
  s.connected = true
  s.closed = false
  discard watchFd(s.fd, s.watchCb)
  s.queueMessage(encodeMessage(mkHello, 0, encodeHello("ellipse-stream-client")))
  true

proc newRemoteSession*(path: string): RemoteSession =
  result = RemoteSession(
    path: path, fd: -1, frameWatched: watched(0'u32), connected: false)
  let session = result
  result.watchCb = proc() =
    if session != nil:
      drainSocket(session)
      flushOut(session)
  result.fd = connectClient(path)
  result.connected = true
  discard watchFd(result.fd, result.watchCb)
  result.queueMessage(encodeMessage(mkHello, 0, encodeHello("ellipse-stream-client")))

proc close*(s: RemoteSession) =
  if s == nil: return
  if s.fd >= 0:
    unwatchFd(s.fd)
    shutdownFd(s.fd)
    closeFd(s.fd)
    s.fd = -1
  s.connected = false
  s.closed = true
