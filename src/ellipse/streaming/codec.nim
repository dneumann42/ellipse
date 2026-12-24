const
  CodecRaw* = 0'u8
  CodecRle* = 1'u8
  LiteralChunk = 4096
  RunChunk = 65535

proc fail(msg: string) {.noreturn.} =
  raise newException(CatchableError, msg)

proc putU32(s: var seq[byte]; v: uint32) {.inline.} =
  s.add [byte(v), byte(v shr 8), byte(v shr 16), byte(v shr 24)]

proc emitLiteral(result: var seq[byte]; pixels: openArray[byte]; first, count: int) =
  if count <= 0: return
  putU32(result, 0x80000000'u32 or uint32(count))
  result.add pixels.toOpenArray(first * 4, (first + count) * 4 - 1)

proc emitRun(result: var seq[byte]; pixels: openArray[byte]; first, count: int) =
  putU32(result, uint32(count - 1))
  result.add pixels.toOpenArray(first * 4, first * 4 + 3)

proc encodeRleInto*(result: var seq[byte]; pixels: openArray[byte]) =
  ## Append RLE packets for pixels to result (no intermediate seq).
  if pixels.len mod 4 != 0:
    fail("rle input byte count not a multiple of 4: " & $pixels.len)
  let count = pixels.len div 4
  if count == 0: return
  # Pixel equality as one uint32 compare (byte order irrelevant), run
  # extension unrolled 4 pixels at a time. Segmentation (run >= 3,
  # LiteralChunk flush) is unchanged, so encoded bytes are identical.
  let words = cast[ptr UncheckedArray[uint32]](unsafeAddr pixels[0])
  var i = 0
  var literalStart = 0
  while i < count:
    let limit = min(count - i, RunChunk)
    let target = words[i]
    var run = 1
    while run + 8 <= limit and words[i + run] == target and
        words[i + run + 1] == target and words[i + run + 2] == target and
        words[i + run + 3] == target and words[i + run + 4] == target and
        words[i + run + 5] == target and words[i + run + 6] == target and
        words[i + run + 7] == target:
      run += 8
    while run + 4 <= limit and words[i + run] == target and
        words[i + run + 1] == target and words[i + run + 2] == target and
        words[i + run + 3] == target:
      run += 4
    while run < limit and words[i + run] == target:
      inc run
    if run >= 3:
      emitLiteral(result, pixels, literalStart, i - literalStart)
      emitRun(result, pixels, i, run)
      i += run
      literalStart = i
    else:
      inc i
      if i - literalStart >= LiteralChunk:
        emitLiteral(result, pixels, literalStart, LiteralChunk)
        literalStart = i
  emitLiteral(result, pixels, literalStart, count - literalStart)

proc encodeRle*(pixels: openArray[byte]): seq[byte] =
  if pixels.len mod 4 == 0 and pixels.len > 0:
    result = newSeqOfCap[byte](min(pixels.len, 65536 + pixels.len div 16))
  encodeRleInto(result, pixels)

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
      copyMem(addr result[outPos], unsafeAddr data[pos], count * 4)
      pos += count * 4
      outPos += count * 4
    else:
      let count = int(control) + 1
      if pos + 4 > data.len: fail("rle run pixel truncated")
      if outPos + count * 4 > expectedBytes: fail("rle run overruns output")
      copyMem(addr result[outPos], unsafeAddr data[pos], 4)
      var filled = 4
      let runBytes = count * 4
      while filled < runBytes:
        let chunk = min(filled, runBytes - filled)
        copyMem(addr result[outPos + filled], addr result[outPos], chunk)
        filled += chunk
      pos += 4
      outPos += runBytes
  if pos != data.len: fail("rle trailing bytes")

proc encodePixels*(pixels: openArray[byte]): tuple[codec: uint8, data: seq[byte]] =
  let encoded = encodeRle(pixels)
  if encoded.len < pixels.len:
    (CodecRle, encoded)
  else:
    (CodecRaw, @pixels)

proc decodePixels*(codec: uint8; data: openArray[byte]; expectedBytes: int): seq[byte] =
  case codec
  of CodecRaw:
    if data.len != expectedBytes:
      fail("raw pixel size mismatch: got " & $data.len & " want " & $expectedBytes)
    result = @data
  of CodecRle:
    result = decodeRle(data, expectedBytes)
  else:
    fail("unknown pixel codec: " & $codec)
