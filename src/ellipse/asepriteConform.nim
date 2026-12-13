## Palette conformance for Aseprite sprites: rewrites .ase/.aseprite files
## to Indexed color mode using a fixed palette (a GIMP .gpl), remapping
## every cel pixel to its nearest palette color. Driven by the
## `--conform-sprites <palette.gpl> [directory]` command-line flag, which
## `startApplication` handles before any window or plugin loads, so an
## ellipse app can be run as the conformance tool:
##
##   bin/gothivania --conform-sprites res/palettes/palette.gpl res
##
## The rewrite is binary surgery, not reserialization: the header is
## patched to indexed, old palette chunks (0x0004/0x0011/0x2019) are
## dropped, one new palette chunk (0x2019) with the palette's colors is
## inserted in the first frame, image cels are rewritten as raw indexed
## data, and every other chunk (layers, tags, slices, user data, ...)
## is copied through byte-for-byte. Tilemap cels and tilesets carrying
## pixel data are rejected rather than silently mangled: flatten those
## in Aseprite first. Running the conformance twice is a no-op.

import std/[algorithm, os, strutils, tables]

import ./aseprite
import ./inflate

export aseprite

type
  ConformSpritesResult* = object
    changed*: seq[string]
    errors*: seq[string]

  ConformCommandResult* = object
    handled*: bool
    success*: bool

const
  conformFlag* = "--conform-sprites"
  paletteChunkType = 0x2019'u16
  oldPaletteChunkType = 0x0004'u16
  oldPalette2ChunkType = 0x0011'u16
  celChunkType = 0x2005'u16
  tilesetChunkType = 0x2023'u16

proc fail(origin, msg: string) {.noreturn.} =
  raise newException(AsepriteError, origin & ": " & msg)

proc bytesOf(text: string): seq[uint8] =
  result = newSeq[uint8](text.len)
  for i, ch in text:
    result[i] = uint8(ch)

proc textOf(data: openArray[uint8]): string =
  result = newString(data.len)
  for i, b in data:
    result[i] = char(b)

proc sliceBytes(data: openArray[uint8]; first, lastExclusive: int): seq[uint8] =
  if first < 0 or lastExclusive < first or lastExclusive > data.len:
    fail("sprite", "internal chunk bounds out of range")
  result = @data[first ..< lastExclusive]

proc getU16(data: openArray[uint8]; pos: int; origin: string): uint16 =
  if pos < 0 or pos + 2 > data.len:
    fail(origin, "unexpected end of data")
  result = uint16(data[pos]) or (uint16(data[pos + 1]) shl 8)

proc getU32(data: openArray[uint8]; pos: int; origin: string): uint32 =
  if pos < 0 or pos + 4 > data.len:
    fail(origin, "unexpected end of data")
  result = uint32(data[pos]) or (uint32(data[pos + 1]) shl 8) or
           (uint32(data[pos + 2]) shl 16) or (uint32(data[pos + 3]) shl 24)

proc putU16(data: var seq[uint8]; value: uint16) =
  data.add(uint8(value and 0xFF))
  data.add(uint8((value shr 8) and 0xFF))

proc putU32(data: var seq[uint8]; value: uint32) =
  data.add(uint8(value and 0xFF))
  data.add(uint8((value shr 8) and 0xFF))
  data.add(uint8((value shr 16) and 0xFF))
  data.add(uint8((value shr 24) and 0xFF))

proc setU16(data: var seq[uint8]; pos: int; value: uint16) =
  data[pos] = uint8(value and 0xFF)
  data[pos + 1] = uint8((value shr 8) and 0xFF)

proc setU32(data: var seq[uint8]; pos: int; value: uint32) =
  data[pos] = uint8(value and 0xFF)
  data[pos + 1] = uint8((value shr 8) and 0xFF)
  data[pos + 2] = uint8((value shr 16) and 0xFF)
  data[pos + 3] = uint8((value shr 24) and 0xFF)

proc appendChunk(data: var seq[uint8]; chunkType: uint16;
                 payload: openArray[uint8]) =
  putU32(data, uint32(6 + payload.len))
  putU16(data, chunkType)
  for b in payload:
    data.add(b)

# -- GPL palette ------------------------------------------------------------

proc parseGplPalette*(text: string; origin = "palette"): seq[AsepriteColor] =
  ## Parse GIMP palette text ("R G B name" lines; headers and `#`
  ## comments skipped). GPL stores no alpha, so entry 0 gets alpha 0
  ## when it is named Transparent, and every other entry is opaque.
  let lines = text.splitLines()
  for lineNo in 0 ..< lines.len:
    let line = lines[lineNo].strip()
    if line.len == 0 or line == "GIMP Palette" or
       line.startsWith("Name:") or line.startsWith("Columns:") or
       line.startsWith("#"):
      continue
    let tokens = line.splitWhitespace()
    if tokens.len < 3:
      fail(origin, "line " & $(lineNo + 1) & ": expected 'R G B name'")
    var rgb: array[3, uint8]
    try:
      for i in 0 .. 2:
        let value = parseInt(tokens[i])
        if value < 0 or value > 255:
          fail(origin, "line " & $(lineNo + 1) & ": channel out of range " &
                       tokens[i])
        rgb[i] = uint8(value)
    except ValueError as e:
      fail(origin, "line " & $(lineNo + 1) & ": " & e.msg)
    let name = if tokens.len > 3: tokens[3 .. ^1].join(" ") else: ""
    let alpha = if result.len == 0 and name.toLowerAscii == "transparent":
                  0'u8
                else:
                  255'u8
    result.add AsepriteColor(r: rgb[0], g: rgb[1], b: rgb[2], a: alpha,
                             name: name)
  if result.len == 0:
    fail(origin, "palette has no colors")
  if result.len > 256:
    fail(origin, "palette has " & $result.len &
                 " colors; indexed sprites hold at most 256")

proc loadGplPalette*(path: string): seq[AsepriteColor] =
  ## The palette in the .gpl file at `path`. Raises IOError when the
  ## file cannot be read and AsepriteError for malformed contents.
  parseGplPalette(readFile(path), path)

# -- pixel remapping --------------------------------------------------------

proc srcBytesPerPixel(depth: AsepriteColorDepth): int =
  case depth
  of acIndexed: 1
  of acGrayscale: 2
  of acRgba: 4

proc nearestPaletteIndex(palette: openArray[AsepriteColor];
                         rgba: array[4, uint8];
                         cache: var Table[array[4, uint8], uint8]): uint8 =
  if rgba in cache:
    return cache[rgba]
  var best = 0
  var bestDist = high(int)
  for i, color in palette:
    let dr = int(rgba[0]) - int(color.r)
    let dg = int(rgba[1]) - int(color.g)
    let db = int(rgba[2]) - int(color.b)
    let da = int(rgba[3]) - int(color.a)
    let dist = dr * dr + dg * dg + db * db + da * da
    if dist < bestDist:
      bestDist = dist
      best = i
  result = uint8(best)
  cache[rgba] = result

proc sourcePixelRgba(sprite: AsepriteFile; pixels: openArray[uint8];
                     pixelIndex: int; layerFlags: uint16;
                     origin: string): array[4, uint8] =
  case sprite.colorDepth
  of acRgba:
    let o = pixelIndex * 4
    [pixels[o], pixels[o + 1], pixels[o + 2], pixels[o + 3]]
  of acGrayscale:
    let o = pixelIndex * 2
    [pixels[o], pixels[o], pixels[o], pixels[o + 1]]
  of acIndexed:
    let index = pixels[pixelIndex]
    if index == sprite.transparentIndex and (layerFlags and 8'u16) == 0:
      [0'u8, 0'u8, 0'u8, 0'u8]
    elif int(index) < sprite.palette.entries.len:
      let c = sprite.palette.entries[int(index)]
      [c.r, c.g, c.b, c.a]
    else:
      fail(origin, "indexed pixel " & $index & " has no palette entry")

proc rewriteCel(payload: openArray[uint8]; sprite: AsepriteFile;
                palette: openArray[AsepriteColor];
                cache: var Table[array[4, uint8], uint8];
                origin: string): seq[uint8] =
  ## One cel chunk payload (after the 6-byte chunk header) rewritten as
  ## a raw indexed image cel. Linked cels pass through unchanged.
  if payload.len < 16:
    fail(origin, "cel chunk is too short")
  let
    layerIndex = int(getU16(payload, 0, origin))
    celType = getU16(payload, 7, origin)
  case celType
  of 1'u16: # linked cel: no pixels of its own
    result = @payload[0 .. ^1]
  of 0'u16, 2'u16:
    if payload.len < 20:
      fail(origin, "image cel chunk is too short")
    if layerIndex < 0 or layerIndex >= sprite.layers.len:
      fail(origin, "cel references missing layer " & $layerIndex)
    let
      width = int(getU16(payload, 16, origin))
      height = int(getU16(payload, 18, origin))
      expected = width * height * srcBytesPerPixel(sprite.colorDepth)
    var rawPixels: seq[uint8]
    if celType == 0'u16:
      if payload.len - 20 != expected:
        fail(origin, "raw cel has " & $(payload.len - 20) &
                     " pixel bytes, expected " & $expected)
      rawPixels = @payload[20 .. ^1]
    else:
      try:
        rawPixels = inflateZlib(payload[20 .. ^1], expected)
      except InflateError as e:
        fail(origin, "cel decompression failed: " & e.msg)
      if rawPixels.len != expected:
        fail(origin, "cel decompressed to " & $rawPixels.len &
                     " bytes, expected " & $expected)
    let layerFlags = sprite.layers[layerIndex].flags
    result = @payload[0 ..< 20]
    result[7] = 0'u8 # cel type 0 (raw image), little-endian
    result[8] = 0'u8
    for pixel in 0 ..< width * height:
      let rgba = sourcePixelRgba(sprite, rawPixels, pixel, layerFlags, origin)
      result.add nearestPaletteIndex(palette, rgba, cache)
  of 3'u16:
    fail(origin, "tilemap cel: flatten the tilemap layer in Aseprite " &
                 "before conforming this sprite")
  else:
    fail(origin, "unsupported cel type " & $celType)

proc checkTileset(payload: openArray[uint8]; origin: string) =
  ## Tilesets with pixel data hold indexed tile images that would need
  ## remapping too; reject them instead of writing stale indices.
  if payload.len < 4:
    fail(origin, "tileset chunk is too short")
  if (getU32(payload, 0, origin) and 2'u32) != 0:
    fail(origin, "tileset with pixel data: flatten or delete the tileset " &
                 "in Aseprite before conforming this sprite")

proc buildPaletteChunk(palette: openArray[AsepriteColor]): seq[uint8] =
  var payload: seq[uint8]
  putU32(payload, uint32(palette.len))
  putU32(payload, 0'u32) # first index
  putU32(payload, uint32(palette.len - 1)) # last index
  for _ in 0 ..< 8:
    payload.add(0'u8)
  for color in palette:
    putU16(payload, if color.name.len > 0: 1'u16 else: 0'u16)
    payload.add([color.r, color.g, color.b, color.a])
    if color.name.len > 0:
      putU16(payload, uint16(color.name.len))
      for ch in color.name:
        payload.add(uint8(ch))
  appendChunk(result, paletteChunkType, payload)

# -- whole-file conformance -------------------------------------------------

proc conformAsepriteBytes*(data: openArray[uint8];
                           palette: openArray[AsepriteColor];
                           origin = "sprite"): seq[uint8] =
  ## `data` rewritten as an indexed sprite using `palette` (at most
  ## 256 entries; entry 0 is the transparency index). Raises
  ## AsepriteError on malformed input or unsupported contents
  ## (tilemaps, tilesets with pixel data).
  if palette.len == 0 or palette.len > 256:
    fail(origin, "palette must hold 1..256 colors, has " & $palette.len)
  let sprite = parseAseprite(data, origin)
  if sprite.frames.len == 0:
    fail(origin, "sprite has no frames")
  let src = @data[0 .. ^1]

  result = sliceBytes(src, 0, 128)
  setU16(result, 12, 8'u16) # color depth: indexed
  result[28] = 0'u8 # transparent index
  setU16(result, 32, uint16(palette.len)) # number of colors

  var cache: Table[array[4, uint8], uint8]
  var pos = 128
  for frameIndex in 0 ..< sprite.frames.len:
    let
      frameSize = int(getU32(src, pos, origin))
      oldCount = int(getU16(src, pos + 6, origin))
      newCount = int(getU32(src, pos + 12, origin))
    if frameSize < 16 or pos + frameSize > src.len:
      fail(origin, "frame " & $frameIndex & " overruns file")
    var frameHeader = sliceBytes(src, pos, pos + 16)
    var frameBody: seq[uint8]
    if frameIndex == 0:
      frameBody.add buildPaletteChunk(palette)
    var outCount = 1 # palette chunk, frame 0 only; fixed below per frame
    if frameIndex != 0:
      outCount = 0
    var chunkPos = pos + 16
    let chunkCount = if newCount != 0: newCount else: oldCount
    for _ in 0 ..< chunkCount:
      let
        chunkSize = int(getU32(src, chunkPos, origin))
        chunkType = getU16(src, chunkPos + 4, origin)
      if chunkSize < 6 or chunkPos + chunkSize > pos + frameSize:
        fail(origin, "chunk overruns frame " & $frameIndex)
      let payload = sliceBytes(src, chunkPos + 6, chunkPos + chunkSize)
      case chunkType
      of oldPaletteChunkType, oldPalette2ChunkType, paletteChunkType:
        discard # dropped; replaced by the palette chunk in frame 0
      of celChunkType:
        let rewritten = rewriteCel(payload, sprite, palette, cache, origin)
        appendChunk(frameBody, celChunkType, rewritten)
        inc outCount
      of tilesetChunkType:
        checkTileset(payload, origin)
        frameBody.add sliceBytes(src, chunkPos, chunkPos + chunkSize)
        inc outCount
      else:
        frameBody.add sliceBytes(src, chunkPos, chunkPos + chunkSize)
        inc outCount
      chunkPos += chunkSize
    setU32(frameHeader, 0, uint32(16 + frameBody.len))
    if newCount != 0:
      setU16(frameHeader, 6, uint16(min(outCount, 0xFFFF)))
      setU32(frameHeader, 12, uint32(outCount))
    else:
      if outCount > 0xFFFF:
        fail(origin, "frame " & $frameIndex & " has too many chunks")
      setU16(frameHeader, 6, uint16(outCount))
      setU32(frameHeader, 12, 0'u32)
    result.add frameHeader
    result.add frameBody
    pos += frameSize

  setU32(result, 0, uint32(result.len))

proc conformAsepriteFile*(path: string;
                          palette: openArray[AsepriteColor]): bool {.discardable.} =
  ## Rewrite the sprite at `path` in place. Returns true when the file
  ## changed; an already-conforming file is left untouched.
  let original = bytesOf(readFile(path))
  let conformed = conformAsepriteBytes(original, palette, path)
  if conformed == original:
    return false
  let tmpPath = parentDir(path) / (extractFileName(path) & ".tmp")
  try:
    writeFile(tmpPath, textOf(conformed))
    moveFile(tmpPath, path)
  except CatchableError:
    try:
      removeFile(tmpPath)
    except CatchableError:
      discard
    raise
  true

proc conformSpritesInDirectory*(dir: string;
                                palette: openArray[AsepriteColor]):
                               ConformSpritesResult =
  ## Conform every .ase/.aseprite under `dir` (recursive) to `palette`.
  ## Per-file failures are collected in `errors` and do not stop the
  ## rest of the directory from being conformed.
  if not dirExists(dir):
    result.errors.add(dir & ": no such directory")
    return
  var paths: seq[string]
  for path in walkDirRec(dir):
    if path.splitFile.ext.toLowerAscii in [".ase", ".aseprite"]:
      paths.add path
  paths.sort()
  for path in paths:
    try:
      if conformAsepriteFile(path, palette):
        result.changed.add path
    except CatchableError as e:
      result.errors.add(path & ": " & e.msg)

# -- command line -----------------------------------------------------------

proc conformUsage(): string =
  "usage: " & conformFlag & " <palette.gpl> [directory]"

proc runConformSpritesCommandLine*(): ConformCommandResult =
  ## Handle `--conform-sprites <palette.gpl> [directory]` (also the
  ## `--conform-sprites=<palette.gpl>` form; directory defaults to
  ## `res` under the working directory). Returns handled=false when
  ## the flag is absent, so normal application startup proceeds.
  let args = commandLineParams()
  var palettePath, directory: string
  var i = 0
  while i < args.len:
    let arg = args[i]
    if arg == conformFlag:
      if i + 1 >= args.len:
        stderr.writeLine("ellipse: " & conformFlag & " needs a palette.gpl\n" &
                         conformUsage())
        return ConformCommandResult(handled: true, success: false)
      palettePath = args[i + 1]
      inc i, 2
    elif arg.startsWith(conformFlag & "="):
      palettePath = arg[conformFlag.len + 1 .. ^1]
      inc i
    else:
      inc i
      continue
    if i < args.len and not args[i].startsWith("-"):
      directory = args[i]
      inc i
  if palettePath.len == 0:
    return ConformCommandResult(handled: false, success: false)
  if directory.len == 0:
    directory = "res"

  var palette: seq[AsepriteColor]
  try:
    palette = loadGplPalette(palettePath)
  except CatchableError as e:
    stderr.writeLine("ellipse: " & e.msg)
    return ConformCommandResult(handled: true, success: false)

  let outcome = conformSpritesInDirectory(directory, palette)
  for path in outcome.changed:
    echo "conformed " & path
  for error in outcome.errors:
    stderr.writeLine("ellipse: " & error)
  echo "conformed " & $outcome.changed.len & " sprite(s) to " & palettePath &
       " in " & directory & " (" & $outcome.errors.len & " error(s))"
  ConformCommandResult(handled: true, success: outcome.errors.len == 0)