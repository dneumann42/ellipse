## Named color palettes: the PICO-8 default, plus plain-text
## palette files (one hex color per line) that a ColorPicker palette
## can be saved to and loaded from.

import std/[os, strutils]
import ./colorMath

type
  Palette* = object
    name*: string
    colors*: seq[Color]

const
  pico8Hex*: array[16, string] = [
    "#000000", "#1D2B53", "#7E2553", "#008751",
    "#AB5236", "#5F574F", "#C2C3C7", "#FFF1E8",
    "#FF004D", "#FFA300", "#FFEC27", "#00E436",
    "#29ADFF", "#83769C", "#FF77A8", "#FFCCAA"]
    ## The PICO-8 palette by index 0..15, verbatim.
  pico8Names*: array[16, string] = [
    "black", "dark blue", "dark purple", "dark green",
    "brown", "dark grey", "light grey", "white",
    "red", "orange", "yellow", "green",
    "blue", "indigo", "pink", "peach"]

proc pico8Colors*(): array[16, Color] =
  ## The PICO-8 colors as chroma colors, parsed from pico8Hex.
  for i, hex in pico8Hex:
    result[i] = parseHtmlHex(hex)

proc pico8Palette*(): Palette =
  ## A fresh palette holding the 16 PICO-8 colors in index order.
  result.name = "PICO-8"
  for ink in pico8Colors():
    result.colors.add ink

proc findColor*(palette: Palette; ink: Color): int =
  ## Index of `ink` (compared on the 8-bit grid) or -1.
  let target = quantize8(ink)
  for i, candidate in palette.colors:
    if quantize8(candidate) == target:
      return i
  -1

proc addColor*(palette: var Palette; ink: Color): bool =
  ## Append `ink` unless the palette already holds it. Returns
  ## whether the palette changed.
  if palette.findColor(ink) >= 0:
    return false
  palette.colors.add quantize8(ink)
  true

proc pico8ColorName*(ink: Color): string =
  ## The PICO-8 name of `ink`, or "" when it is not a PICO-8 color.
  let target = quantize8(ink)
  for i, candidate in pico8Colors():
    if candidate == target:
      return pico8Names[i]
  ""

proc formatPalette*(palette: Palette): string =
  ## Palette file text: `;` comments, an optional `name:` line, then
  ## one `#RRGGBB` (or `#RRGGBBAA` when translucent) per line.
  result = "; Ellipse palette - one sRGB hex color per line.\n"
  if palette.name.len > 0:
    result &= "name: " & palette.name & "\n"
  for ink in palette.colors:
    let snapped = quantize8(ink)
    result &= (if snapped.a < 1'f32: formatHexAlpha(snapped)
               else: formatHex(snapped)) & "\n"

proc parsePaletteText*(text: string): tuple[palette: Palette, errors: seq[string]] =
  ## Parse palette file text (see formatPalette). Blank lines and
  ## `;` comments are skipped; a `#` line that is not a color is a
  ## comment too, so hand-written files with #-comments still load.
  ## Bad lines are reported in `errors` ("line N: ...") and skipped.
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
  ## Write `palette` to `path` (parent directories are created) and
  ## return the path. Raises IOError on failure.
  let parent = parentDir(path)
  if parent.len > 0:
    createDir(parent)
  writeFile(path, formatPalette(palette))
  path

proc tryLoadPalette*(path: string): tuple[ok: bool, palette: Palette, error: string] =
  ## Load a palette file. `ok` is false (with `error` set) when the
  ## file is missing or holds no colors at all; a few bad lines in an
  ## otherwise good file do not fail the load.
  try:
    let (palette, errors) = parsePaletteText(readFile(path))
    if palette.colors.len == 0:
      let detail = if errors.len > 0: " (" & errors[0] & ")" else: ""
      return (false, palette, "no colors found in " & path & detail)
    (true, palette, "")
  except IOError as error:
    (false, Palette(), "could not read " & path & ": " & error.msg)
