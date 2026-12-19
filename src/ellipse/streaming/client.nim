import std/[math, options]
import chroma
import vmath
import ./codec
import ./[protocol, inputWire]
import ./transport
import ../drawing/artist2d
import ../platform/fdwatch
import ../ui/watched
import ../ui/runtime/interest
import ../ui/widgets/context

export artist2d, watched, inputWire

type
  RemoteSession* = ref object
    path*: string
    fd*: cint
    decoder: FrameDecoder
    artist: Artist2D
    mirror: Texture2D
    mirrorPixels: seq[byte]
    canvasW*, canvasH*: int
    pendingPixels: seq[byte]
    coverage: seq[uint8]
    coveredCount: int
    pendingW, pendingH: int
    hasPendingConfigure*: bool
    appliedSeqValid: bool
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
    editorState*: EditorStateMsg
    editorStateWatched*: Watched[uint32]
    watchCb: FdCallback
    wakeProc*: proc() {.closure.}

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
  if not s.connected or s.closed: return
  for b in framed: s.outQueue.add b
  flushOut(s)

proc sendViewport*(s: RemoteSession; logical: Vec2; pixelScale: float32) =
  if not s.connected or s.closed: return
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

proc sendEditorCmd*(s: RemoteSession; msg: EditorCmdMsg) =
  s.queueMessage(encodeMessage(mkEditorCmd, 0, encodeEditorCmd(msg)))

proc sendAckFor(s: RemoteSession; seq: uint32) =
  s.queueMessage(encodeMessage(mkAck, seq, []))

proc uploadRect(s: RemoteSession; rect: DeviceRect) =
  if s.artist == nil or s.mirror == nil: return
  let pixels = cast[ptr UncheckedArray[ColorRGBA]](unsafeAddr s.mirrorPixels[0])
  s.artist.updateTexture(s.mirror, (x: int(rect.x), y: int(rect.y),
    w: int(rect.w), h: int(rect.h)),
    pixels.toOpenArray(0, s.mirrorPixels.len div 4 - 1))

proc ensureMirror(s: RemoteSession) =
  if s.artist == nil or not s.hasConfigure or s.hasPendingConfigure: return
  if s.mirror != nil and s.canvasW > 0 and
      int(s.mirror.size.x) == s.canvasW and int(s.mirror.size.y) == s.canvasH:
    return
  if s.mirror != nil:
    s.artist.destroyTexture(s.mirror)
    s.mirror = nil
  let pixelBytes = s.canvasW * s.canvasH * 4
  if s.mirrorPixels.len != pixelBytes:
    s.mirrorPixels = newSeq[byte](pixelBytes)
  if s.canvasW > 0 and s.canvasH > 0:
    s.mirror = s.artist.createTexture(s.canvasW, s.canvasH, s.mirrorPixels, Nearest)

proc clearPendingConfigure(s: RemoteSession) =
  s.hasPendingConfigure = false
  s.pendingPixels.setLen(0)
  s.coverage.setLen(0)
  s.coveredCount = 0
  s.pendingW = 0
  s.pendingH = 0

proc beginPendingConfigure(s: RemoteSession; w, h: int) =
  s.hasPendingConfigure = true
  s.pendingW = w
  s.pendingH = h
  s.pendingPixels = newSeq[byte](w * h * 4)
  s.coverage = newSeq[uint8](w * h)
  s.coveredCount = 0

proc swapPendingDisplay(s: RemoteSession) =
  ## a full-coverage frame landed for the pending size: promote the
  ## staged pixels to the display mirror in one step, so a resize (or a
  ## hotload restart at a new size) never presents a blank texture
  if s.artist != nil and s.pendingW > 0 and s.pendingH > 0:
    if s.mirror != nil:
      s.artist.destroyTexture(s.mirror)
      s.mirror = nil
    s.mirror = s.artist.createTexture(s.pendingW, s.pendingH,
      s.pendingPixels, Nearest)
  s.mirrorPixels = move(s.pendingPixels)
  s.clearPendingConfigure()
  s.hasFrame = true

proc applyFrame(s: RemoteSession; frame: FrameMsg) =
  if s.appliedSeqValid and frame.seq <= s.appliedSeq: return
  var expected = 0
  for rect in frame.rects:
    expected += int(rect.w) * int(rect.h) * 4
  var pixels: seq[byte]
  try:
    pixels = decodePixels(frame.codec, frame.pixels, expected)
  except CatchableError as e:
    stderr.writeLine("ellipse-stream: bad frame ", frame.seq, ": ", e.msg)
    return
  if not s.hasPendingConfigure:
    ensureMirror(s)
  let dstW = if s.hasPendingConfigure: s.pendingW else: s.canvasW
  let dstH = if s.hasPendingConfigure: s.pendingH else: s.canvasH
  let dstLen = if s.hasPendingConfigure: s.pendingPixels.len
               else: s.mirrorPixels.len
  let dstPtr = if dstLen > 0:
      cast[ptr UncheckedArray[byte]](if s.hasPendingConfigure:
        unsafeAddr s.pendingPixels[0] else: unsafeAddr s.mirrorPixels[0])
    else: nil
  var offset = 0
  for rect in frame.rects:
    let rw = int(rect.w)
    let rh = int(rect.h)
    for row in 0 ..< rh:
      let dy = int(rect.y) + row
      if dstPtr != nil and dy >= 0 and dy < dstH:
        let dstBase = (dy * dstW + int(rect.x)) * 4
        for col in 0 ..< rw:
          let dx = int(rect.x) + col
          if dx < 0 or dx >= dstW: continue
          let di = dstBase + col * 4
          if di >= 0 and di + 4 <= dstLen:
            dstPtr[di] = pixels[offset + col * 4]
            dstPtr[di + 1] = pixels[offset + col * 4 + 1]
            dstPtr[di + 2] = pixels[offset + col * 4 + 2]
            dstPtr[di + 3] = pixels[offset + col * 4 + 3]
      offset += rw * 4
    if s.hasPendingConfigure:
      let x0 = max(0, int(rect.x))
      let y0 = max(0, int(rect.y))
      let x1 = min(s.pendingW, int(rect.x) + rw)
      let y1 = min(s.pendingH, int(rect.y) + rh)
      for yy in y0 ..< y1:
        let base = yy * s.pendingW
        for xx in x0 ..< x1:
          let ci = base + xx
          if ci < s.coverage.len and s.coverage[ci] == 0:
            s.coverage[ci] = 1
            inc s.coveredCount
    elif int(rect.x) + rw <= dstW and int(rect.y) + rh <= dstH:
      uploadRect(s, rect)
  s.appliedSeq = frame.seq
  s.appliedSeqValid = true
  if s.hasPendingConfigure:
    if s.pendingW > 0 and s.pendingH > 0 and
        s.coveredCount >= s.pendingW * s.pendingH:
      swapPendingDisplay(s)
      inc s.frameCounter
      s.frameWatched := s.frameCounter
      if s.wakeProc != nil: s.wakeProc()
  else:
    s.hasFrame = true
    inc s.frameCounter
    s.frameWatched := s.frameCounter
    if s.wakeProc != nil: s.wakeProc()
  sendAckFor(s, frame.seq)

proc handleServerMessage(s: RemoteSession; msg: WireMessage) =
  case msg.kind
  of mkConfigure:
    let cfg = decodeConfigure(msg.payload)
    s.logicalW = cfg.logicalW
    s.logicalH = cfg.logicalH
    s.pixelScale = cfg.pixelScale
    s.canvasW = int(cfg.canvasW)
    s.canvasH = int(cfg.canvasH)
    s.hasConfigure = true
    let mirrorW = if s.mirror != nil: int(s.mirror.size.x) else: 0
    let mirrorH = if s.mirror != nil: int(s.mirror.size.y) else: 0
    if s.mirror != nil and s.canvasW == mirrorW and s.canvasH == mirrorH:
      ## display mirror already has the configured size: frames apply
      ## to it directly and any staged resize scratch is obsolete
      if s.hasPendingConfigure:
        s.clearPendingConfigure()
    elif s.hasPendingConfigure and s.pendingW == s.canvasW and
        s.pendingH == s.canvasH:
      discard ## keep accumulating coverage for this size
    else:
      ## new display size: stage incoming frames in scratch and keep
      ## painting the old mirror until a full-coverage frame lands, so
      ## the resize never flashes a blank texture
      s.beginPendingConfigure(s.canvasW, s.canvasH)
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
  of mkEditorState:
    s.editorState = decodeEditorState(msg.payload)
    s.editorStateWatched := s.editorStateWatched.value + 1
    if s.wakeProc != nil: s.wakeProc()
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
  s.clearPendingConfigure()
  s.appliedSeqValid = false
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
    path: path, fd: -1, frameWatched: watched(0'u32),
    editorStateWatched: watched(0'u32), connected: false)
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
