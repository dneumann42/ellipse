import std/[monotimes, options, sets, strutils]
import vmath
import ./[pixelFrame, protocol, inputWire, transport]
import ../drawing/artist2d
import ../platform/fdwatch
import ../ui/watched
import ../ui/runtime/interest
import ../ui/widgets/context

export artist2d, watched, inputWire

type
  Outgoing = object
    kind: MessageKind
    bytes: seq[byte]
    sent: int

  RemoteSession* = ref object
    path*: string
    fd*: cint
    decoder: FrameDecoder
    artist: Artist2D
    mirror: Texture2D
    display: PixelPlane
    assembler: FrameAssembler
    dirty: HashSet[tuple[x, y: int]]
    canvasW*, canvasH*: int
    logicalW*, logicalH*: float32
    pixelScale*: float32
    hasConfigure*, hasPendingConfigure*: bool
    frameWatched*: Watched[uint32]
    hasFrame*: bool
    appliedSeq*: uint32
    cursorKindInt*: int
    cursorVisible*: bool
    Closed*, connected*, terminal*: bool
    incompatible*: bool
    waitForHello, greeted: bool
    serverTitle*, streamError*: string
    outgoing: seq[Outgoing]
    lastViewportW*, lastViewportH*, lastViewportScale*: float32
    viewportSent*: bool
    viewportRevision, displayRevision: uint32
    frameCounter: uint32
    editorState*: EditorStateMsg
    editorStateWatched*: Watched[uint32]
    watchCb: FdCallback
    wakeProc*: proc() {.closure.}

const UploadTile = 64

proc cursor*(s: RemoteSession): CursorKind =
  if s.cursorKindInt >= 0 and s.cursorKindInt <= ord(CursorKind.WResize):
    CursorKind(s.cursorKindInt)
  else:
    CursorKind.Default

proc frameSeq*(s: RemoteSession): uint32 {.inline.} =
  s.frameWatched.value

proc logicalSize*(s: RemoteSession): Vec2 {.inline.} =
  vec2(s.logicalW, s.logicalH)

proc mirrorTexture*(s: RemoteSession): Texture2D {.inline.} =
  s.mirror

proc displayExtent*(s: RemoteSession): Vec2 {.inline.} =
  vec2(float32(s.canvasW), float32(s.canvasH))

proc canvasPixels*(s: RemoteSession): seq[byte] =
  s.display.packed()

proc viewportMatches*(s: RemoteSession; logical: Vec2; scale: float32): bool =
  s.connected and s.hasFrame and s.displayRevision == s.viewportRevision and
    s.lastViewportW == logical.x and s.lastViewportH == logical.y and
    s.lastViewportScale == scale

proc wake(s: RemoteSession) =
  if s.wakeProc != nil: s.wakeProc()

proc dropConnection(s: RemoteSession) =
  if s.fd >= 0:
    unwatchFd(s.fd)
    shutdownFd(s.fd)
    closeFd(s.fd)
    s.fd = -1
  s.connected = false
  s.Closed = true
  s.decoder = FrameDecoder()
  s.hasConfigure = false
  s.hasPendingConfigure = false
  s.hasFrame = false
  s.cursorVisible = false
  s.assembler = FrameAssembler()
  s.dirty.clear()
  s.outgoing.setLen(0)
  s.viewportSent = false
  s.viewportRevision = 0
  s.wake()

proc flushOut(s: RemoteSession) =
  if not s.connected or (s.waitForHello and not s.greeted): return
  try:
    while s.outgoing.len > 0:
      template item: untyped = s.outgoing[0]
      let before = item.sent
      if not trySend(s.fd, item.bytes, item.sent):
        s.dropConnection()
        return
      if item.sent == item.bytes.len: s.outgoing.delete(0)
      elif item.sent == before: break
    watchWritable(s.fd, s.outgoing.len > 0)
  except CatchableError as e:
    stderr.writeLine("ellipse-stream: client send: ", e.msg)
    s.dropConnection()

proc queueMessage(s: RemoteSession; kind: MessageKind; seq: uint32;
                  payload: openArray[byte]; immediate = true) =
  if not s.connected: return
  let item = Outgoing(kind: kind, bytes: encodeMessage(kind, seq, payload))
  if kind == MessageKind.Viewport and s.outgoing.len > 0 and
      s.outgoing[^1].kind == MessageKind.Viewport and s.outgoing[^1].sent == 0:
    s.outgoing[^1] = item
  else:
    s.outgoing.add item
  if immediate: s.flushOut()

proc sendViewport*(s: RemoteSession; logical: Vec2; pixelScale: float32) =
  if not (logical.x > 0 and logical.y > 0 and pixelScale > 0): return
  if s.viewportSent and logical.x == s.lastViewportW and
      logical.y == s.lastViewportH and pixelScale == s.lastViewportScale:
    return
  s.lastViewportW = logical.x
  s.lastViewportH = logical.y
  s.lastViewportScale = pixelScale
  if not s.connected: return
  s.viewportSent = true
  inc s.viewportRevision
  s.queueMessage(MessageKind.Viewport, s.viewportRevision,
    encodeViewport(logical.x, logical.y, pixelScale))

proc sendInput*(s: RemoteSession; msg: InputMsg) =
  s.queueMessage(MessageKind.Input, 0, encodeInput(msg))

proc sendFocus*(s: RemoteSession; msg: FocusMsg) =
  s.queueMessage(MessageKind.Focus, 0, encodeFocus(msg))

proc sendQuit*(s: RemoteSession; reason = "") =
  s.queueMessage(MessageKind.Quit, 0, encodeText(reason))

proc sendEditorCmd*(s: RemoteSession; msg: EditorCmdMsg) =
  s.queueMessage(MessageKind.EditorCmd, 0, encodeEditorCmd(msg))

proc addDamage(s: RemoteSession; r: DeviceRect) =
  for y in int(r.y) div UploadTile .. int(r.y + r.h - 1) div UploadTile:
    for x in int(r.x) div UploadTile .. int(r.x + r.w - 1) div UploadTile:
      s.dirty.incl (x, y)

proc dirtyRects(s: RemoteSession): seq[DeviceRect] =
  let w = s.assembler.plane.width
  let h = s.assembler.plane.height
  for y in 0 ..< (h + UploadTile - 1) div UploadTile:
    var x = 0
    while x * UploadTile < w:
      if (x, y) notin s.dirty:
        inc x
        continue
      let start = x
      inc x
      while x * UploadTile < w and (x, y) in s.dirty: inc x
      let r = DeviceRect(x: uint32(start * UploadTile), y: uint32(y * UploadTile),
        w: uint32(min(w, x * UploadTile) - start * UploadTile),
        h: uint32(min(h - y * UploadTile, UploadTile)))
      if result.len > 0 and result[^1].x == r.x and result[^1].w == r.w and
          result[^1].y + result[^1].h == r.y:
        result[^1].h += r.h
      else:
        result.add r

proc upload(s: RemoteSession; source: PixelPlane; rects: openArray[DeviceRect]) =
  if s.artist == nil or source.width == 0 or source.height == 0: return
  let extent = vec2(float32(source.width), float32(source.height))
  var areas: seq[bumpy.Rect]
  if s.mirror == nil:
    areas.add rect(0, 0, extent.x, extent.y)
  else:
    for r in rects:
      areas.add rect(float32(r.x), float32(r.y), float32(r.w), float32(r.h))
  s.mirror = s.artist.updatePixelTexture(s.mirror, extent, source.stride,
    source.bytes, areas)

proc promote(s: RemoteSession) =
  let cfg = s.assembler.cfg
  let w = int(cfg.canvasW)
  let h = int(cfg.canvasH)
  let rects = s.dirtyRects()
  s.upload(s.assembler.plane, rects)
  s.display.setExtent(w, h)
  for r in rects: s.display.copyRect(s.assembler.plane, r)
  s.dirty.clear()
  s.logicalW = cfg.logicalW
  s.logicalH = cfg.logicalH
  s.pixelScale = cfg.pixelScale
  s.canvasW = w
  s.canvasH = h
  s.displayRevision = cfg.revision
  s.hasFrame = true
  inc s.frameCounter
  s.frameWatched := s.frameCounter
  s.wake()

proc handleServerMessage(s: RemoteSession; msg: WireMessage) =
  case msg.kind
  of Configure:
    let cfg = decodeConfigure(msg.payload)
    if cfg.revision > s.viewportRevision or (cfg.revision == s.viewportRevision and
        (cfg.logicalW != s.lastViewportW or cfg.logicalH != s.lastViewportH or
         cfg.pixelScale != s.lastViewportScale)):
      raise newException(StreamError, "stream frame acknowledges an unknown viewport")
    s.assembler.start(msg.seq, cfg)
    s.hasPendingConfigure = true
    s.hasConfigure = true
  of Frame:
    let frame = decodeFramePayload(msg.seq, msg.payload)
    discard s.assembler.apply(frame)
    for r in frame.rects: s.addDamage(r)
  of FrameEnd:
    if msg.payload.len != 0: raise newException(StreamError, "invalid stream frame end")
    s.assembler.commit(msg.seq)
    s.hasPendingConfigure = false
    s.appliedSeq = msg.seq
    if s.assembler.cfg.revision == s.viewportRevision:
      s.promote()
    s.queueMessage(MessageKind.Ack, msg.seq, [], immediate = false)
  of Cursor:
    let decoded = decodeCursor(msg.payload)
    s.cursorKindInt = int(decoded.kind)
    s.cursorVisible = decoded.visible
    s.wake()
  of Hello:
    let hello = decodeHello(msg.payload)
    s.serverTitle = hello.title
    s.greeted = true
  of Bye:
    s.terminal = true
    s.dropConnection()
  of EditorState:
    s.editorState = decodeEditorState(msg.payload)
    s.editorStateWatched := s.editorStateWatched.value + 1
    s.wake()
  else:
    discard

proc drainSocket(s: RemoteSession) =
  if not s.connected: return
  let deadline = getMonoTime().ticks + 2_000_000
  try:
    while s.connected:
      let msg = s.decoder.tryTake()
      if msg.isSome:
        s.handleServerMessage(msg.get)
      else:
        case tryRecv(s.fd, s.decoder)
        of Data:
          discard
        of Eagain:
          break
        of Eof:
          s.dropConnection()
          break
      if s.connected and getMonoTime().ticks >= deadline:
        rescheduleFd(s.fd)
        break
  except CatchableError as e:
    s.streamError = e.msg
    s.incompatible = e.msg.startsWith("stream version mismatch")
    s.terminal = s.incompatible
    stderr.writeLine("ellipse-stream: client receive: ", e.msg)
    s.dropConnection()
  s.flushOut()

proc setArtist*(s: RemoteSession; artist: Artist2D) =
  if s.artist != artist:
    if s.mirror != nil: s.artist.destroyTexture(s.mirror)
    s.mirror = nil
    s.artist = artist
  if s.mirror == nil: s.upload(s.display, [])

proc poll*(s: RemoteSession; artist: Artist2D) =
  s.setArtist(artist)
  s.drainSocket()

proc connect(s: RemoteSession) =
  s.fd = connectClient(s.path)
  s.connected = true
  s.Closed = false
  s.greeted = false
  s.streamError.setLen(0)
  discard watchFd(s.fd, s.watchCb)
  s.queueMessage(MessageKind.Hello, 0, encodeHello("ellipse-stream-client"))
  if s.lastViewportW > 0:
    s.sendViewport(vec2(s.lastViewportW, s.lastViewportH), s.lastViewportScale)

proc canReconnect*(s: RemoteSession; replacedPeer = false): bool =
  not s.terminal or (replacedPeer and s.incompatible)

proc tryReconnect*(s: RemoteSession; replacedPeer = false): bool =
  if not s.canReconnect(replacedPeer): return false
  s.terminal = false
  s.incompatible = false
  if s.connected: return true
  try:
    s.connect()
  except CatchableError:
    return false
  s.connected

proc newRemoteSession*(path: string; waitForHello = false): RemoteSession =
  result = RemoteSession(path: path, fd: -1, Closed: true, waitForHello: waitForHello,
    frameWatched: watched(0'u32), editorStateWatched: watched(0'u32))
  let session = result
  result.watchCb = proc() = session.drainSocket()
  result.connect()

proc close*(s: RemoteSession) =
  if s == nil: return
  s.terminal = true
  s.dropConnection()
  if s.mirror != nil:
    s.artist.destroyTexture(s.mirror)
    s.mirror = nil
  s.watchCb = nil
