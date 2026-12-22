import std/[math, options]
import ./codec

const
  protocolMagic* = 0x50534C45'u32
  protocolVersion* = (1'u32 shl 16) or 5'u32
  headerSize* = 20
  maxPayload* = 64 * 1024 * 1024
  maxText* = 1_000_000

proc streamVersionStamp*(binary: string): string =
  binary & ".stream-version"

proc hasCurrentStreamVersion*(binary: string): bool =
  try:
    readFile(streamVersionStamp(binary)) == $protocolVersion
  except IOError:
    false

type
  StreamError* = object of CatchableError

  MessageKind* = enum
    mkHello = 0, mkConfigure, mkFrame, mkCursor, mkBye,
    mkViewport, mkInput, mkFocus, mkQuit, mkAck, mkWindowAction,
    mkEditorCmd, mkEditorState, mkFrameEnd

  DeviceRect* = object
    x*, y*, w*, h*: uint32

  ConfigureMsg* = object
    logicalW*, logicalH*, pixelScale*: float32
    canvasW*, canvasH*: uint32
    full*: bool
    revision*, baseline*: uint32

  FrameMsg* = object
    seq*: uint32
    codec*: uint8
    rects*: seq[DeviceRect]
    pixels*: seq[byte]

  KeyMsg* = object
    kind*: uint8
    shift*, ctrl*, alt*: bool
    ch*: int32
    text*: string

  InputMsg* = object
    pointerX*, pointerY*: float32
    hasPressed*: bool
    pressedX*, pressedY*: float32
    hasReleased*: bool
    releasedX*, releasedY*: float32
    pressedButton*: uint8
    releasedButton*: uint8
    held*, middleHeld*: bool
    wheelX*, wheelY*: float32
    keys*: seq[KeyMsg]
    released*: seq[KeyMsg]
    pressure*, tiltX*, tiltY*, pinchScale*: float32
    timestamp*: uint64

  FocusMsg* = object
    windowFocused*, viewFocused*, pointerInside*: bool

  EditorCmdKind* = enum
    ecSelectAt = 0, ecSetMap, ecSetSelection, ecReloadStop

  EditorMapEntry* = object
    path*: seq[int] ## indexes into the widget body element tree
    widgetId*: string ## explicit widget id emitted for this call
    name*: string ## widget proc name (region identity derivation)
    isContainer*: bool

  EditorCmdMsg* = object
    kind*: EditorCmdKind
    x*, y*: float32 ## canvas-local logical coords (ecSelectAt)
    path*: seq[int] ## selection path (ecSetSelection)
    map*: seq[EditorMapEntry] ## bounds registry (ecSetMap)

  EditorStateMsg* = object
    hasSelection*: bool
    path*: seq[int]
    message*: string

  WireMessage* = object
    kind*: MessageKind
    seq*: uint32
    payload*: seq[byte]

proc fail(msg: string) {.noreturn.} =
  raise newException(StreamError, msg)

proc putU8(s: var seq[byte]; v: uint8) {.inline.} =
  s.add v

proc putU16(s: var seq[byte]; v: uint16) {.inline.} =
  s.add byte(v and 0xff'u16)
  s.add byte((v shr 8) and 0xff'u16)

proc putU32(s: var seq[byte]; v: uint32) {.inline.} =
  s.add byte(v and 0xff'u32)
  s.add byte((v shr 8) and 0xff'u32)
  s.add byte((v shr 16) and 0xff'u32)
  s.add byte((v shr 24) and 0xff'u32)

proc putI32(s: var seq[byte]; v: int32) {.inline.} =
  putU32(s, cast[uint32](v))

proc putU64(s: var seq[byte]; v: uint64) {.inline.} =
  putU32(s, uint32(v and 0xffffffff'u64))
  putU32(s, uint32(v shr 32))

proc putF32(s: var seq[byte]; v: float32) {.inline.} =
  putU32(s, cast[uint32](v))

proc putBool(s: var seq[byte]; v: bool) {.inline.} =
  putU8(s, if v: 1'u8 else: 0'u8)

proc putStr(s: var seq[byte]; v: string) =
  if v.len > maxText: fail("stream text too large: " & $v.len)
  putU32(s, uint32(v.len))
  for c in v: s.add byte(c)

proc putBytes(s: var seq[byte]; v: openArray[byte]) {.inline.} =
  s.add v

type Reader = object
  data: ptr UncheckedArray[byte]
  len, pos: int

proc reader(data: openArray[byte]; pos = 0): Reader =
  result.len = data.len
  result.pos = pos
  if data.len > 0:
    result.data = cast[ptr UncheckedArray[byte]](unsafeAddr data[0])

proc need(r: Reader; n: int) =
  if n < 0 or r.pos + n > r.len:
    fail("stream payload truncated at " & $r.pos & " need " & $n & " have " & $r.len)

proc getU8(r: var Reader): uint8 =
  r.need(1)
  result = r.data[r.pos]
  inc r.pos

proc getU16(r: var Reader): uint16 =
  r.need(2)
  result = uint16(r.data[r.pos]) or (uint16(r.data[r.pos + 1]) shl 8)
  r.pos += 2

proc getU32(r: var Reader): uint32 =
  r.need(4)
  result = uint32(r.data[r.pos]) or (uint32(r.data[r.pos + 1]) shl 8) or
    (uint32(r.data[r.pos + 2]) shl 16) or (uint32(r.data[r.pos + 3]) shl 24)
  r.pos += 4

proc getI32(r: var Reader): int32 {.inline.} =
  cast[int32](getU32(r))

proc getU64(r: var Reader): uint64 {.inline.} =
  uint64(getU32(r)) or (uint64(getU32(r)) shl 32)

proc getF32(r: var Reader): float32 {.inline.} =
  cast[float32](getU32(r))

proc getBool(r: var Reader): bool {.inline.} =
  getU8(r) != 0

proc getStr(r: var Reader): string =
  let n = int(getU32(r))
  if n < 0 or n > maxText: fail("stream text length invalid: " & $n)
  r.need(n)
  result = newString(n)
  if n > 0: copyMem(addr result[0], addr r.data[r.pos], n)
  r.pos += n

proc getBytes(r: var Reader; n: int): seq[byte] =
  r.need(n)
  result = newSeqUninit[byte](n)
  if n > 0: copyMem(addr result[0], addr r.data[r.pos], n)
  r.pos += n

proc atEnd(r: Reader): bool {.inline.} =
  r.pos == r.len

proc encodeMessage*(kind: MessageKind; seq: uint32; payload: openArray[byte]): seq[byte] =
  putU32(result, protocolMagic)
  putU32(result, protocolVersion)
  putU32(result, seq)
  putU16(result, uint16(kind))
  putU16(result, 0)
  putU32(result, uint32(payload.len))
  putBytes(result, payload)

type FrameDecoder* = object
  buf*: seq[byte]
  start*: int

proc feed*(d: var FrameDecoder; data: openArray[byte]) =
  d.buf.add data

proc compact(d: var FrameDecoder) =
  if d.start == 0: return
  if d.start == d.buf.len:
    d.buf.setLen(0)
    d.start = 0
  elif d.start > 65536:
    let remaining = d.buf.len - d.start
    moveMem(addr d.buf[0], addr d.buf[d.start], remaining)
    d.buf.setLen(remaining)
    d.start = 0

proc tryTake*(d: var FrameDecoder): Option[WireMessage] =
  let avail = d.buf.len - d.start
  if avail < headerSize: return none(WireMessage)
  var r = reader(d.buf, d.start)
  let magic = getU32(r)
  if magic != protocolMagic:
    fail("stream bad magic: " & $magic)
  let version = getU32(r)
  if version != protocolVersion:
    fail("stream version mismatch: got " & $version & " want " & $protocolVersion)
  let msgSeq = getU32(r)
  let kindRaw = getU16(r)
  discard getU16(r)
  let payloadLen = getU32(r)
  if payloadLen > uint32(maxPayload):
    fail("stream payload too large: " & $payloadLen)
  if avail < headerSize + int(payloadLen): return none(WireMessage)
  if kindRaw > uint16(high(MessageKind)):
    fail("stream unknown message kind: " & $kindRaw)
  var payload: seq[byte]
  payload = getBytes(r, int(payloadLen))
  d.start = r.pos
  compact(d)
  some(WireMessage(kind: MessageKind(kindRaw), seq: msgSeq, payload: payload))

proc encodeHello*(title: string): seq[byte] =
  putU32(result, protocolVersion)
  putStr(result, title)

proc decodeHello*(payload: openArray[byte]): tuple[version: uint32, title: string] =
  var r = reader(payload)
  result.version = getU32(r)
  result.title = getStr(r)
  if not atEnd(r): fail("hello payload has trailing bytes")

proc encodeConfigure*(msg: ConfigureMsg): seq[byte] =
  putF32(result, msg.logicalW)
  putF32(result, msg.logicalH)
  putF32(result, msg.pixelScale)
  putU32(result, msg.canvasW)
  putU32(result, msg.canvasH)
  putBool(result, msg.full)
  putU32(result, msg.revision)
  putU32(result, msg.baseline)

proc decodeConfigure*(payload: openArray[byte]): ConfigureMsg =
  var r = reader(payload)
  result.logicalW = getF32(r)
  result.logicalH = getF32(r)
  result.pixelScale = getF32(r)
  result.canvasW = getU32(r)
  result.canvasH = getU32(r)
  result.full = getBool(r)
  result.revision = getU32(r)
  result.baseline = getU32(r)
  if not atEnd(r): fail("configure payload has trailing bytes")

proc putU32At(s: var seq[byte]; pos: int; v: uint32) {.inline.} =
  s[pos] = byte(v)
  s[pos + 1] = byte(v shr 8)
  s[pos + 2] = byte(v shr 16)
  s[pos + 3] = byte(v shr 24)

proc putU16At(s: var seq[byte]; pos: int; v: uint16) {.inline.} =
  s[pos] = byte(v)
  s[pos + 1] = byte(v shr 8)

proc encodeFrameMessage*(seq: uint32; rects: openArray[DeviceRect];
                         pixels: openArray[byte]): seq[byte] =
  ## One-allocation framed mkFrame message: header placeholder,
  ## payload header (codec byte + rect table), then RLE packets
  ## appended directly into the message buffer. Falls back to raw
  ## pixels (truncating the packets) when RLE is not smaller.
  ## Bytes are identical to encodeMessage(mkFrame, seq,
  ## encodeFramePayload(codec, rects, data)) for the chosen codec.
  let capEstimate = headerSize + 5 + rects.len * 8 +
    min(pixels.len, 65536 + pixels.len div 16)
  result = newSeqOfCap[byte](capEstimate)
  result.setLen(headerSize)
  result.add codecRle
  putU32(result, uint32(rects.len))
  for rect in rects:
    putU16(result, uint16(rect.x))
    putU16(result, uint16(rect.y))
    putU16(result, uint16(rect.w))
    putU16(result, uint16(rect.h))
  let payloadStart = result.len
  encodeRleInto(result, pixels)
  if result.len - payloadStart >= pixels.len:
    result.setLen(payloadStart)
    result.add pixels
    result[headerSize] = codecRaw
  putU32At(result, 0, protocolMagic)
  putU32At(result, 4, protocolVersion)
  putU32At(result, 8, seq)
  putU16At(result, 12, uint16(mkFrame))
  putU16At(result, 14, 0)
  putU32At(result, 16, uint32(result.len - headerSize))

proc encodeFramePayload*(codec: uint8; rects: openArray[DeviceRect];
                        pixels: openArray[byte]): seq[byte] =
  putU8(result, codec)
  putU32(result, uint32(rects.len))
  for rect in rects:
    putU16(result, uint16(rect.x))
    putU16(result, uint16(rect.y))
    putU16(result, uint16(rect.w))
    putU16(result, uint16(rect.h))
  putBytes(result, pixels)

proc decodeFramePayload*(seq: uint32; payload: openArray[byte]): FrameMsg =
  var r = reader(payload)
  result.seq = seq
  result.codec = getU8(r)
  let count = getU32(r)
  if count > 4096: fail("frame rect count invalid: " & $count)
  for _ in 0 ..< int(count):
    result.rects.add DeviceRect(x: uint32(getU16(r)), y: uint32(getU16(r)),
      w: uint32(getU16(r)), h: uint32(getU16(r)))
  result.pixels = getBytes(r, r.len - r.pos)

proc encodeCursor*(kind: uint8; visible: bool): seq[byte] =
  putU8(result, kind)
  putBool(result, visible)

proc decodeCursor*(payload: openArray[byte]): tuple[kind: uint8, visible: bool] =
  var r = reader(payload)
  result.kind = getU8(r)
  result.visible = getBool(r)

proc encodeText*(text: string): seq[byte] =
  putStr(result, text)

proc decodeText*(payload: openArray[byte]): string =
  var r = reader(payload)
  result = getStr(r)
  if not atEnd(r): fail("text payload has trailing bytes")

proc encodeViewport*(logicalW, logicalH, pixelScale: float32): seq[byte] =
  putF32(result, logicalW)
  putF32(result, logicalH)
  putF32(result, pixelScale)

proc decodeViewport*(payload: openArray[byte]): tuple[w, h, scale: float32] =
  var r = reader(payload)
  result.w = getF32(r)
  result.h = getF32(r)
  result.scale = getF32(r)
  if not atEnd(r): fail("viewport payload has trailing bytes")
  let w = ceil(result.w.float64 * result.scale.float64)
  let h = ceil(result.h.float64 * result.scale.float64)
  if not (result.w > 0 and result.h > 0 and result.scale > 0 and
           w >= 1 and h >= 1 and w <= 16384 and h <= 16384 and
           w * h <= float64(maxPayload div 2)):
    fail("invalid stream viewport")

proc encodeKey(s: var seq[byte]; key: KeyMsg) =
  putU8(s, key.kind)
  var flags: uint8 = 0
  if key.shift: flags = flags or 1
  if key.ctrl: flags = flags or 2
  if key.alt: flags = flags or 4
  putU8(s, flags)
  putI32(s, key.ch)
  putStr(s, key.text)

proc decodeKey(r: var Reader): KeyMsg =
  result.kind = getU8(r)
  let flags = getU8(r)
  result.shift = (flags and 1) != 0
  result.ctrl = (flags and 2) != 0
  result.alt = (flags and 4) != 0
  result.ch = getI32(r)
  result.text = getStr(r)

proc encodeInput*(msg: InputMsg): seq[byte] =
  putF32(result, msg.pointerX)
  putF32(result, msg.pointerY)
  putBool(result, msg.hasPressed)
  putF32(result, msg.pressedX)
  putF32(result, msg.pressedY)
  putBool(result, msg.hasReleased)
  putF32(result, msg.releasedX)
  putF32(result, msg.releasedY)
  putU8(result, msg.pressedButton)
  putU8(result, msg.releasedButton)
  putBool(result, msg.held)
  putBool(result, msg.middleHeld)
  putF32(result, msg.wheelX)
  putF32(result, msg.wheelY)
  putU32(result, uint32(msg.keys.len))
  for key in msg.keys: encodeKey(result, key)
  putU32(result, uint32(msg.released.len))
  for key in msg.released: encodeKey(result, key)
  putF32(result, msg.pressure)
  putF32(result, msg.tiltX)
  putF32(result, msg.tiltY)
  putF32(result, msg.pinchScale)
  putU64(result, msg.timestamp)

proc decodeInput*(payload: openArray[byte]): InputMsg =
  var r = reader(payload)
  result.pointerX = getF32(r)
  result.pointerY = getF32(r)
  result.hasPressed = getBool(r)
  result.pressedX = getF32(r)
  result.pressedY = getF32(r)
  result.hasReleased = getBool(r)
  result.releasedX = getF32(r)
  result.releasedY = getF32(r)
  result.pressedButton = getU8(r)
  result.releasedButton = getU8(r)
  result.held = getBool(r)
  result.middleHeld = getBool(r)
  result.wheelX = getF32(r)
  result.wheelY = getF32(r)
  let keyCount = int(getU32(r))
  if keyCount < 0 or keyCount > 100_000: fail("input key count invalid: " & $keyCount)
  for _ in 0 ..< keyCount: result.keys.add decodeKey(r)
  let releasedCount = int(getU32(r))
  if releasedCount < 0 or releasedCount > 100_000:
    fail("input released count invalid: " & $releasedCount)
  for _ in 0 ..< releasedCount: result.released.add decodeKey(r)
  result.pressure = getF32(r)
  result.tiltX = getF32(r)
  result.tiltY = getF32(r)
  result.pinchScale = getF32(r)
  result.timestamp = getU64(r)
  if not atEnd(r): fail("input payload has trailing bytes")

proc encodeFocus*(msg: FocusMsg): seq[byte] =
  putBool(result, msg.windowFocused)
  putBool(result, msg.viewFocused)
  putBool(result, msg.pointerInside)

proc decodeFocus*(payload: openArray[byte]): FocusMsg =
  var r = reader(payload)
  result.windowFocused = getBool(r)
  result.viewFocused = getBool(r)
  result.pointerInside = getBool(r)

proc encodePath(s: var seq[byte]; path: openArray[int]) =
  putU32(s, uint32(path.len))
  for i in path: putI32(s, int32(i))

proc decodePath(r: var Reader): seq[int] =
  let n = int(getU32(r))
  if n < 0 or n > 100_000: fail("editor path length invalid: " & $n)
  for _ in 0 ..< n: result.add int(getI32(r))

proc encodeEditorCmd*(msg: EditorCmdMsg): seq[byte] =
  putU8(result, uint8(msg.kind))
  putF32(result, msg.x)
  putF32(result, msg.y)
  encodePath(result, msg.path)
  putU32(result, uint32(msg.map.len))
  for e in msg.map:
    encodePath(result, e.path)
    putStr(result, e.widgetId)
    putStr(result, e.name)
    putBool(result, e.isContainer)

proc decodeEditorCmd*(payload: openArray[byte]): EditorCmdMsg =
  var r = reader(payload)
  result.kind = EditorCmdKind(getU8(r))
  result.x = getF32(r)
  result.y = getF32(r)
  result.path = decodePath(r)
  let n = int(getU32(r))
  if n < 0 or n > 100_000: fail("editor map count invalid: " & $n)
  for _ in 0 ..< n:
    var e: EditorMapEntry
    e.path = decodePath(r)
    e.widgetId = getStr(r)
    e.name = getStr(r)
    e.isContainer = getBool(r)
    result.map.add e
  if not atEnd(r): fail("editor cmd payload has trailing bytes")

proc encodeEditorState*(msg: EditorStateMsg): seq[byte] =
  putBool(result, msg.hasSelection)
  encodePath(result, msg.path)
  putStr(result, msg.message)

proc decodeEditorState*(payload: openArray[byte]): EditorStateMsg =
  var r = reader(payload)
  result.hasSelection = getBool(r)
  result.path = decodePath(r)
  result.message = getStr(r)
  if not atEnd(r): fail("editor state payload has trailing bytes")
