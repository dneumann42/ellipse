import std/[options, os, unittest]
import ellipse/streaming/[codec, pixelFrame, protocol, transport]

suite "stream protocol":
  test "message roundtrip survives split feeds":
    let payload = encodeConfigure(ConfigureMsg(
      logicalW: 800, logicalH: 600, pixelScale: 2, canvasW: 1600, canvasH: 1200, full: true))
    let framed = encodeMessage(MessageKind.Configure, 7, payload)
    var decoder = FrameDecoder()
    var got: Option[WireMessage]
    for i, b in framed:
      decoder.feed([b])
      if i < framed.len - 1:
        doAssert got.isNone
      got = decoder.tryTake()
    doAssert got.isSome
    doAssert got.get.kind == MessageKind.Configure
    doAssert got.get.seq == 7
    let decoded = decodeConfigure(got.get.payload)
    doAssert decoded.logicalW == 800 and decoded.pixelScale == 2
    doAssert decoded.canvasW == 1600 and decoded.full

  test "frame payload and input roundtrip":
    let frame = decodeFramePayload(42, encodeFramePayload(1,
      [DeviceRect(x: 1, y: 2, w: 3, h: 4)], [byte(9), byte(8), byte(7)]))
    doAssert frame.seq == 42 and frame.codec == 1
    doAssert frame.rects.len == 1 and frame.rects[0].w == 3
    doAssert frame.pixels == [byte(9), byte(8), byte(7)]
    let input = decodeInput(encodeInput(InputMsg(
      pointerX: 10, pointerY: 20, hasPressed: true, pressedX: 10, pressedY: 20,
      pressedButton: 1, held: true, wheelX: 0, wheelY: -3,
      keys: @[protocol.Letter(shift: true, ch: ord('a'))],
      released: @[protocol.Right()])))
    doAssert input.hasPressed and input.held and input.wheelY == -3
    case input.keys[0]:
    of protocol.Letter(ch):
      doAssert ch == ord('a') and input.keys[0].shift
    else:
      doAssert false
    doAssert (case input.released[0]: of Right: true else: false)

  test "bad magic and truncation fail":
    var decoder = FrameDecoder()
    decoder.feed([byte(0), byte(1), byte(2), byte(3), byte(4), byte(5),
      byte(6), byte(7), byte(8), byte(9), byte(10), byte(11),
      byte(12), byte(13), byte(14), byte(15), byte(16), byte(17),
      byte(18), byte(19)])
    expect(StreamError):
      discard decoder.tryTake()

suite "stream codec":
  test "rle roundtrips runs and literals":
    var pixels: seq[byte]
    for _ in 0 ..< 100:
      pixels.add [byte(255), byte(0), byte(0), byte(255)]
    for i in 0 ..< 50:
      pixels.add [byte(i), byte(i + 1), byte(i + 2), byte(255)]
    let encoded = encodeRle(pixels)
    doAssert decodeRle(encoded, pixels.len) == pixels
    let (codec, data) = encodePixels(pixels)
    doAssert codec == CodecRle
    doAssert decodePixels(codec, data, pixels.len) == pixels

  test "rle rejects corruption":
    expect(CatchableError):
      discard decodeRle([byte(1), byte(2)], 8)

suite "stream transport":
  test "unix socket loopback carries framed messages":
    let path = getTempDir() / "ellipse-stream-test.sock"
    removeSocket(path)
    defer: removeSocket(path)
    let listener = bindServer(path)
    defer: closeFd(listener)
    let clientFd = connectClient(path)
    defer: closeFd(clientFd)
    let serverFd = acceptClient(listener, 2000)
    doAssert serverFd >= 0
    defer: closeFd(serverFd)
    let framed = encodeMessage(MessageKind.Hello, 0, encodeHello("Gallery"))
    doAssert sendAllBlocking(clientFd, framed)
    var raw: seq[byte]
    var decoder = FrameDecoder()
    var got: Option[WireMessage]
    for _ in 0 ..< 100:
      case tryRecv(serverFd, raw)
      of Data:
        decoder.feed(raw)
        raw.setLen(0)
        got = decoder.tryTake()
        if got.isSome: break
      of Eagain:
        discard pollFd(serverFd, 1, 100)
      of Eof:
        break
    doAssert got.isSome
    doAssert decodeHello(got.get.payload).title == "Gallery"

suite "stream pixel transactions":
  test "unchanged overlap is implicit and a single change emits one pixel":
    var plane: PixelPlane
    let bounds = DeviceRect(w: 3, h: 2)
    plane.setExtent(3, 2)
    var pixels = newSeq[byte](24)
    var changed: seq[DeviceRect]
    for (r, offset) in plane.changedRuns([bounds], pixels, 0, 0):
      changed.add r
    doAssert changed.len == 2
    changed.setLen(0)
    for (r, offset) in plane.changedRuns([bounds], pixels, 3, 2):
      changed.add r
    doAssert changed.len == 0
    pixels[16] = 1
    for (r, offset) in plane.changedRuns([bounds], pixels, 3, 2):
      changed.add r
      doAssert offset == 16
    doAssert changed == @[DeviceRect(x: 1, y: 1, w: 1, h: 1)]
    plane.setExtent(2, 1)
    for (r, offset) in plane.changedRuns([DeviceRect(w: 2, h: 1)], pixels.toOpenArray(0, 7), 2, 1):
      doAssert false, "shrink emitted a pixel"

  test "client rejects an incomplete frame and a delta with the wrong baseline":
    var f: FrameAssembler
    let cfg = ConfigureMsg(logicalW: 2, logicalH: 2, pixelScale: 1,
      canvasW: 2, canvasH: 2, full: true, revision: 1)
    f.start(0, cfg)
    let oneRow = FrameMsg(seq: 0, codec: CodecRaw,
      rects: @[DeviceRect(w: 2, h: 1)], pixels: newSeq[byte](8))
    discard f.apply(oneRow)
    discard f.apply(oneRow)
    expect(StreamError):
      f.commit(0)
    discard f.apply(FrameMsg(seq: 0, codec: CodecRaw,
      rects: @[DeviceRect(y: 1, w: 2, h: 1)], pixels: newSeq[byte](8)))
    f.commit(0)
    var delta = cfg
    delta.full = false
    delta.baseline = 1
    expect(StreamError):
      f.start(1, delta)
    delta.baseline = 0
    f.start(1, delta)
    f.commit(1)
