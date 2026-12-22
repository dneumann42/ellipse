import std/[math, os, strutils]
import ./colorMath

type
  Palette* = object
    name*: string
    colors*: seq[Color]
    names*: seq[string]
      ## per-entry names (GPL files carry them); empty, or parallel to
      ## colors ("" where an entry is unnamed)

const
  pico8Hex*: array[16, string] = [
    "#000000", "#1D2B53", "#7E2553", "#008751",
    "#AB5236", "#5F574F", "#C2C3C7", "#FFF1E8",
    "#FF004D", "#FFA300", "#FFEC27", "#00E436",
    "#29ADFF", "#83769C", "#FF77A8", "#FFCCAA"]
  pico8Names*: array[16, string] = [
    "black", "dark blue", "dark purple", "dark green",
    "brown", "dark grey", "light grey", "white",
    "red", "orange", "yellow", "green",
    "blue", "indigo", "pink", "peach"]

proc pico8Colors*(): array[16, Color] =
  for i, hex in pico8Hex:
    result[i] = parseHtmlHex(hex)

proc pico8Palette*(): Palette =
  result.name = "PICO-8"
  for i, ink in pico8Colors():
    result.colors.add ink
    result.names.add pico8Names[i]

proc findColor*(palette: Palette; ink: Color): int =
  ## index on the 8-bit grid, or -1 if not found
  let target = quantize8(ink)
  for i, candidate in palette.colors:
    if quantize8(candidate) == target:
      return i
  -1

proc addColor*(palette: var Palette; ink: Color): bool =
  ## appends (quantized) unless already there; returns whether it changed
  if palette.findColor(ink) >= 0:
    return false
  palette.colors.add quantize8(ink)
  if palette.names.len > 0:
    palette.names.add ""
  true

proc paletteColorName*(palette: Palette; ink: Color): string =
  ## the palette's own name for a color, "" when unnamed/not present
  if palette.names.len == 0:
    return ""
  let found = palette.findColor(ink)
  if found >= 0 and found < palette.names.len:
    return palette.names[found]
  ""

proc pico8ColorName*(ink: Color): string =
  ## "" if not a PICO-8 color
  let target = quantize8(ink)
  for i, candidate in pico8Colors():
    if candidate == target:
      return pico8Names[i]
  ""

proc formatPalette*(palette: Palette): string =
  ## `;` comments, optional `name:`, then one `#RRGGBB[AA]` per line
  result = "; Ellipse palette - one sRGB hex color per line.\n"
  if palette.name.len > 0:
    result &= "name: " & palette.name & "\n"
  for ink in palette.colors:
    let snapped = quantize8(ink)
    result &= (if snapped.a < 1'f32: formatHexAlpha(snapped)
               else: formatHex(snapped)) & "\n"

proc parsePaletteText*(text: string): tuple[palette: Palette, errors: seq[string]] =
  ## blank/`;` skipped. a bad `#` line counts as a comment (hand-written
  ## files), other bad lines go to `errors` and are skipped.
  var lineNo = 0
  for line in text.splitLines():
    inc lineNo
    let trimmed = line.strip
    if trimmed.len == 0 or trimmed.startsWith(";"):
      continue
    if trimmed.toLowerAscii.startsWith("name:"):
      result.palette.name = trimmed[5 .. ^1].strip
      continue
    let parsed = parseHexColor(trimmed)
    if parsed.ok:
      result.palette.colors.add quantize8(parsed.value)
    elif trimmed.startsWith("#"):
      continue
    else:
      result.errors.add "line " & $lineNo & ": could not parse " & trimmed

proc savePaletteToFile*(palette: Palette; path: string): string =
  let parent = parentDir(path)
  if parent.len > 0:
    createDir(parent)
  writeFile(path, formatPalette(palette))
  path

proc tryLoadPalette*(path: string): tuple[ok: bool, palette: Palette, error: string] =
  ## ok=false when missing or no colors at all; a few bad lines in an
  ## otherwise good file don't fail it
  try:
    let (palette, errors) = parsePaletteText(readFile(path))
    if palette.colors.len == 0:
      let detail = if errors.len > 0: " (" & errors[0] & ")" else: ""
      return (false, palette, "no colors found in " & path & detail)
    (true, palette, "")
  except IOError as error:
    (false, Palette(), "could not read " & path & ": " & error.msg)

proc parseGplPalette*(text: string): tuple[palette: Palette, errors: seq[string]] =
  ## GIMP Palette (.gpl) text: an optional "GIMP Palette" header,
  ## Name:/Columns: lines, then one "R G B name" entry per line (the
  ## name is the rest of the line and may be absent). Blank lines and
  ## "#" comments are skipped; bad lines go to errors and are skipped.
  ## Entry order and duplicates are preserved; colors are opaque.
  var lineNo = 0
  for line in text.splitLines():
    inc lineNo
    let trimmed = line.strip
    if trimmed.len == 0 or trimmed.startsWith("#"):
      continue
    let lower = trimmed.toLowerAscii
    if lower == "gimp palette":
      continue
    if lower.startsWith("name:"):
      result.palette.name = trimmed[5 .. ^1].strip
      continue
    if lower.startsWith("columns:"):
      let value = trimmed[8 .. ^1].strip
      try:
        discard parseInt(value)
      except ValueError:
        result.errors.add "line " & $lineNo & ": could not parse " & trimmed
      continue
    let tokens = trimmed.splitWhitespace()
    var rgb: array[3, int]
    var bad = tokens.len < 3
    if not bad:
      for i in 0 .. 2:
        try:
          rgb[i] = parseInt(tokens[i])
        except ValueError:
          bad = true
          break
        if rgb[i] < 0 or rgb[i] > 255:
          bad = true
          break
    if bad:
      result.errors.add "line " & $lineNo & ": could not parse " & trimmed
      continue
    let entryName = if tokens.len > 3: tokens[3 .. ^1].join(" ") else: ""
    result.palette.colors.add quantize8(color(float32(rgb[0]) / 255'f32,
      float32(rgb[1]) / 255'f32, float32(rgb[2]) / 255'f32))
    result.palette.names.add entryName

proc formatGplPalette*(palette: Palette): string =
  ## GIMP Palette text; any count of colors, per-entry names kept when
  ## the palette carries them. GPL has no alpha: entries write opaque.
  result = "GIMP Palette\n"
  if palette.name.len > 0:
    result &= "Name: " & palette.name & "\n"
  result &= "Columns: 16\n#\n"
  for i, ink in palette.colors:
    let snapped = quantize8(ink)
    proc channelByte(v: float32): int =
      int(round(clamp01(v) * 255'f32))
    result &= $channelByte(snapped.r) & " " & $channelByte(snapped.g) &
              " " & $channelByte(snapped.b)
    if i < palette.names.len and palette.names[i].len > 0:
      result &= " " & palette.names[i]
    result &= "\n"

proc tryLoadGplPalette*(path: string): tuple[ok: bool, palette: Palette, error: string] =
  ## ok=false when missing or no colors at all; a few bad lines in an
  ## otherwise good file don't fail it
  try:
    let (palette, errors) = parseGplPalette(readFile(path))
    if palette.colors.len == 0:
      let detail = if errors.len > 0: " (" & errors[0] & ")" else: ""
      return (false, palette, "no colors found in " & path & detail)
    (true, palette, "")
  except IOError as error:
    (false, Palette(), "could not read " & path & ": " & error.msg)
