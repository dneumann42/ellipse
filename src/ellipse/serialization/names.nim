import std/unicode
import ./errors

const
  MaxEncodedSegment* = 251

func hexDigitValue(c: char): int =
  if c in {'0'..'9'}:
    ord(c) - ord('0')
  elif c in {'a'..'f'}:
    ord(c) - ord('a') + 10
  else:
    -1

proc encodeSegment*(name: string): string {.raises: [SerializationError].} =
  if name.len == 0:
    failSerialization(SerializationErrorKind.InvalidName, "Names must not be empty")
  if validateUtf8(name) >= 0:
    failSerialization(SerializationErrorKind.InvalidName, "Name is not valid UTF-8: '" & name & "'")
  if name.len * 2 > MaxEncodedSegment:
    failSerialization(SerializationErrorKind.InvalidName, "Name is too long: '" & name & "'")
  const Digits = "0123456789abcdef"
  result = newString(name.len * 2)
  for i, ch in name:
    let b = ord(ch)
    result[i * 2] = Digits[b shr 4]
    result[i * 2 + 1] = Digits[b and 15]

proc decodeSegment*(encoded: string): string {.raises: [SerializationError].} =
  if encoded.len == 0 or encoded.len mod 2 != 0 or encoded.len > MaxEncodedSegment:
    failSerialization(SerializationErrorKind.InvalidName, "Invalid encoded segment: '" & encoded & "'")
  result = newString(encoded.len div 2)
  for i in 0 ..< result.len:
    let hi = hexDigitValue(encoded[i * 2])
    let lo = hexDigitValue(encoded[i * 2 + 1])
    if hi < 0 or lo < 0:
      failSerialization(SerializationErrorKind.InvalidName, "Invalid encoded segment: '" & encoded & "'")
    result[i] = char((hi shl 4) or lo)
  if validateUtf8(result) >= 0:
    failSerialization(SerializationErrorKind.InvalidName, "Encoded segment does not decode to valid UTF-8: '" & encoded & "'")
  if encodeSegment(result) != encoded:
    failSerialization(SerializationErrorKind.InvalidName, "Encoded segment is not canonical: '" & encoded & "'")
