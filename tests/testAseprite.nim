import std/[os, strutils, unittest]
import sdl3
import ellipse/drawing/artist2d
import ellipse/[aseprite, asepriteConform, asepriteTexture, inflate, resources]
import ellipse/platform/video

# Aseprite files read straight into RGBA, and loaded as Texture2D resources
# through the resource manager. Ported from the old ellipse atlas test,
# minus the atlas half (no owl settings in this version).

const
  fixtures = currentSourcePath.parentDir / "fixtures"
  grassPath = fixtures / "grass.aseprite"
  dir = "build/aseprite-test"

removeDir(dir)
createDir(dir)

proc hexBytes(text: string): seq[uint8] =
  for i in countup(0, text.high, 2):
    result.add uint8(parseHexInt(text[i .. i + 1]))

proc text(bytes: openArray[uint8]): string =
  for b in bytes:
    result.add char(b)

proc expectAsepriteError(path: string) =
  var raised = false
  try:
    discard loadAseprite(path)
  except AsepriteError:
    raised = true
  check raised

suite "inflate":
  const sample = "hello hello hello owl owl owl"

  test "fixed Huffman block":
    check inflateZlib(hexBytes("78dacb48cdc9c957c84022f3cb73601800a2d70ad3")).text == sample

  test "stored block":
    check inflateZlib(hexBytes("7801011d00e2ff68656c6c6f2068656c6c6f2068656c6c6f206f776c206f776c206f776ca2d70ad3")).text == sample

  test "rejects a bad checksum":
    expect InflateError:
      discard inflateZlib(hexBytes("78dacb48cdc9c957c84022f3cb73601800a2d70ad4"))

suite "aseprite":
  test "loads and renders a tile":
    let sprite = loadAseprite(grassPath)
    check sprite.width == 64
    check sprite.height == 64
    check sprite.colorDepth == acRgba
    check sprite.frames.len == 1
    check sprite.layers.len > 0
    check sprite.frames[0].cels.len > 0
    let pixels = sprite.renderFrameRgba(0)
    check pixels.len == 64 * 64 * 4
    var visible = false
    for i in countup(0, pixels.high, 4):
      if pixels[i + 3] != 0 and (pixels[i] != 0 or pixels[i + 1] != 0 or pixels[i + 2] != 0):
        visible = true
        break
    check visible

  test "parses from memory":
    var data = newSeq[uint8](readFile(grassPath).len)
    for i, ch in readFile(grassPath):
      data[i] = uint8(ch)
    let sprite = parseAseprite(data, "grass.aseprite")
    check sprite.path == "grass.aseprite"
    check sprite.renderFrameRgba(0).len == 64 * 64 * 4

  test "rejects a bad file magic":
    var data = readFile(grassPath)
    data[4] = char(0)
    data[5] = char(0)
    writeFile(dir / "bad-magic.aseprite", data)
    expectAsepriteError(dir / "bad-magic.aseprite")

  test "rejects a truncated header":
    writeFile(dir / "truncated.aseprite", "\0\1\2\3")
    expectAsepriteError(dir / "truncated.aseprite")

  test "rejects a bad frame magic":
    var data = readFile(grassPath)
    data[132] = char(0)
    data[133] = char(0)
    writeFile(dir / "bad-frame.aseprite", data)
    expectAsepriteError(dir / "bad-frame.aseprite")

  test "rejects a corrupt cel":
    var data = readFile(grassPath)
    data[^8] = char(uint8(data[^8]) xor 0xFF)
    writeFile(dir / "bad-cel.aseprite", data)
    expectAsepriteError(dir / "bad-cel.aseprite")

suite "aseprite palette conformance":
  const tinyPaletteText = """GIMP Palette
Name: Tiny
Columns: 4
#
0 0 0 Transparent
0 0 0 Black
255 0 0 Red
0 255 0 Green
0 0 255 Blue
255 255 255 White
"""

  proc fileBytes(path: string): seq[uint8] =
    result = newSeq[uint8](readFile(path).len)
    for i, ch in readFile(path):
      result[i] = uint8(ch)

  test "parses a palette, transparent slot first":
    let palette = parseGplPalette(tinyPaletteText)
    check palette.len == 6
    check palette[0].a == 0 and palette[0].name == "Transparent"
    check palette[1].a == 255 and palette[1].name == "Black"
    check palette[3].g == 255 and palette[3].name == "Green"

  test "rewrites an RGBA sprite as indexed on the palette":
    let palette = parseGplPalette(tinyPaletteText)
    let conformed = conformAsepriteBytes(fileBytes(grassPath), palette)
    let sprite = parseAseprite(conformed, "grass.aseprite")
    check sprite.colorDepth == acIndexed
    check sprite.transparentIndex == 0
    check sprite.width == 64 and sprite.height == 64
    check sprite.palette.entries.len == palette.len
    for i, color in palette:
      check sprite.palette.entries[i] == color
    var allowed: seq[array[4, uint8]]
    for color in palette:
      allowed.add [color.r, color.g, color.b, color.a]
    let pixels = sprite.renderFrameRgba(0)
    for i in countup(0, pixels.high, 4):
      check [pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]] in allowed
    check conformAsepriteBytes(conformed, palette) == conformed

  test "conforms every sprite in a directory, idempotently":
    let palette = parseGplPalette(tinyPaletteText)
    let conformDir = dir / "sprites"
    createDir(conformDir / "nested")
    writeFile(conformDir / "nested" / "tile.aseprite", readFile(grassPath))
    writeFile(conformDir / "notes.txt", "not a sprite")
    let first = conformSpritesInDirectory(conformDir, palette)
    check first.errors.len == 0
    check first.changed.len == 1
    let sprite = loadAseprite(conformDir / "nested" / "tile.aseprite")
    check sprite.colorDepth == acIndexed
    check sprite.palette.entries.len == palette.len
    check conformSpritesInDirectory(conformDir, palette).changed.len == 0
    check readFile(conformDir / "notes.txt") == "not a sprite"

  test "rejects garbage":
    expect AsepriteError:
      discard conformAsepriteBytes(@[1'u8, 2, 3], parseGplPalette(tinyPaletteText))

suite "aseprite texture params":
  test "defaults match other Texture2D resources":
    let parsed = parseAsepriteTextureParams("")
    check parsed.filter == Linear
    check parsed.frame == 0

  test "reads filter and frame":
    let parsed = parseAsepriteTextureParams("filter=nearest; frame=2")
    check parsed.filter == Nearest
    check parsed.frame == 2

  test "rejects bad params":
    expect AsepriteError:
      discard parseAsepriteTextureParams("filter=cubic")
    expect AsepriteError:
      discard parseAsepriteTextureParams("frame=-1")
    expect AsepriteError:
      discard parseAsepriteTextureParams("bogus=1")

  test "recognises aseprite paths":
    check isAsepritePath("hero.aseprite")
    check isAsepritePath("hero.ASE")
    check not isAsepritePath("hero.png")

func pixel(pixels: seq[ColorRGBX]; width, x, y: int): ColorRGBX =
  pixels[y * width + x]

suite "aseprite textures through ResourceManager":
  test "load, draw, read back, unload (needs a GPU)":
    doAssert initEllipseVideo(offscreen = true), $getError()
    defer: sdl3.quit()
    let artist = createArtist2D(nil)
    defer: artist.close()
    var res = ResourceManager.init(artist)
    defer: discard res.close()
    let canvas = artist.createCanvas(64, 64)
    defer: artist.destroyCanvas(canvas)

    let tex = res.load(Texture2D, "grass", grassPath, "filter=nearest")
    check tex.size == vec2(64, 64)
    check tex.filter == Nearest
    check cast[pointer](res.get(Texture2D, "grass")) == cast[pointer](tex)
    check res.sprite("grass").region == rect(0, 0, 64, 64)

    let direct = artist.loadAsepriteTexture(grassPath, filter = Nearest)
    check direct.size == vec2(64, 64)
    defer: artist.destroyTexture(direct)

    let h = res.loadAsync(Texture2D, "grassAsync", grassPath, "filter=nearest")
    check res.wait(h, 5000)
    check h.get.size == vec2(64, 64)
    check h.get.filter == Nearest

    var pack = resourcePack("sprites")
    pack.addAsepriteTexture("grassPack", grassPath, Nearest)
    check res.loadPack(pack).ok
    check res.has("grassPack")
    check res.get(Texture2D, "grassPack").filter == Nearest

    # draw the loaded texture and read back an opaque pixel, which the
    # composited frame must agree with exactly
    let frame = loadAseprite(grassPath).renderFrameRgba(0)
    var px, py = -1
    for y in 0 ..< 64:
      for x in 0 ..< 64:
        let i = (y * 64 + x) * 4
        if frame[i + 3] == 255 and (frame[i] != 0 or frame[i + 1] != 0 or frame[i + 2] != 0):
          px = x
          py = y
          break
      if px >= 0:
        break
    doAssert px >= 0, "grass fixture has no opaque pixel to check"
    let src = (py * 64 + px) * 4
    artist.beginFrame()
    artist.setTarget(canvas, some(transparent2D))
    artist.draw(res.sprite("grass"), rect(0, 0, 64, 64))
    artist.endFrame()
    let pixels = artist.readPixels(canvas)
    check pixels.pixel(64, px, py) ==
      rgbx(frame[src], frame[src + 1], frame[src + 2], frame[src + 3])

    check res.unload("grass")
    check res.unload("grassAsync")
    check res.unloadPack("sprites").len == 0
    check not res.has("grass") and not res.has("grassAsync") and not res.has("grassPack")