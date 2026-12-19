const
  codecRaw* = 0'u8
  codecRle* = 1'u8
  literalChunk = 4096
  runChunk = 65535

proc fail(msg: string) {.noreturn.} =
  raise newException(CatchableError, msg)

proc putU32(s: var seq[byte]; v: uint32) {.inline.} =
  s.add byte(v and 0xff'u32)
  s.add byte((v shr 8) and 0xff'u32)
  s.add byte((v shr 16) and 0xff'u32)
  s.add byte((v shr 24) and 0xff'u32)

proc samePixel(pixels: openArray[byte]; a, b: int): bool {.inline.} =
  pixels[a * 4] == pixels[b * 4] and pixels[a * 4 + 1] == pixels[b * 4 + 1] and
    pixels[a * 4 + 2] == pixels[b * 4 + 2] and pixels[a * 4 + 3] == pixels[b * 4 + 3]

proc emitLiteral(result: var seq[byte]; pixels: openArray[byte]; first, count: int) =
  if count <= 0: return
  putU32(result, 0x80000000'u32 or uint32(count))
  for i in 0 ..< count * 4:
    result.add pixels[first * 4 + i]

proc emitRun(result: var seq[byte]; pixels: openArray[byte]; first, count: int) =
  putU32(result, uint32(count - 1))
  for i in 0 ..< 4:
    result.add pixels[first * 4 + i]

proc encodeRle*(pixels: openArray[byte]): seq[byte] =
  if pixels.len mod 4 != 0:
    fail("rle input byte count not a multiple of 4: " & $pixels.len)
  let count = pixels.len div 4
  var i = 0
  var literalStart = 0
  while i < count:
    var run = 1
    while i + run < count and run < runChunk and samePixel(pixels, i, i + run):
      inc run
    if run >= 3:
      emitLiteral(result, pixels, literalStart, i - literalStart)
      emitRun(result, pixels, i, run)
      i += run
      literalStart = i
    else:
      inc i
      if i - literalStart >= literalChunk:
        emitLiteral(result, pixels, literalStart, literalChunk)
        literalStart = i
  emitLiteral(result, pixels, literalStart, count - literalStart)

proc readPacket(data: openArray[byte]; pos: var int): uint32 =
  if pos + 4 > data.len: fail("rle packet truncated")
  result = uint32(data[pos]) or (uint32(data[pos + 1]) shl 8) or
    (uint32(data[pos + 2]) shl 16) or (uint32(data[pos + 3]) shl 24)
  pos += 4

proc decodeRle*(data: openArray[byte]; expectedBytes: int): seq[byte] =
  if expectedBytes < 0 or expectedBytes mod 4 != 0:
    fail("rle expected size invalid: " & $expectedBytes)
  result = newSeq[byte](expectedBytes)
  var pos = 0
  var outPos = 0
  while outPos < expectedBytes:
    let control = readPacket(data, pos)
    if (control and 0x80000000'u32) != 0:
      let count = int(control and 0x7fffffff'u32)
      if count <= 0: fail("rle literal count invalid")
      if pos + count * 4 > data.len: fail("rle literal truncated")
      if outPos + count * 4 > expectedBytes: fail("rle literal overruns output")
      for i in 0 ..< count * 4:
        result[outPos + i] = data[pos + i]
      pos += count * 4
      outPos += count * 4
    else:
      let count = int(control) + 1
      if pos + 4 > data.len: fail("rle run pixel truncated")
      if outPos + count * 4 > expectedBytes: fail("rle run overruns output")
      for p in 0 ..< count:
        for i in 0 ..< 4:
          result[outPos + p * 4 + i] = data[pos + i]
      pos += 4
      outPos += count * 4
  if pos != data.len: fail("rle trailing bytes")

proc encodePixels*(pixels: openArray[byte]): tuple[codec: uint8, data: seq[byte]] =
  let encoded = encodeRle(pixels)
  if encoded.len < pixels.len:
    (codecRle, encoded)
  else:
    (codecRaw, @pixels)

proc decodePixels*(codec: uint8; data: openArray[byte]; expectedBytes: int): seq[byte] =
  case codec
  of codecRaw:
    if data.len != expectedBytes:
      fail("raw pixel size mismatch: got " & $data.len & " want " & $expectedBytes)
    result = @data
  of codecRle:
    result = decodeRle(data, expectedBytes)
  else:
    fail("unknown pixel codec: " & $codec)
