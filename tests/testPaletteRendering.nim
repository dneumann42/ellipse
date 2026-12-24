## Palette enforcement: CPU nearest-color mirror plus GPU paint
## checks (builtin basic + SDF shaders, sprite textures incl.
## indexed aseprite textures, clear colors) over an offscreen
## Artist2D canvas. Pixel asserts allow +-2 per channel: lavapipe
## truncates float->byte conversions the way it pleases.

import std/[math, unittest]
import chroma, sdl3
import ellipse/drawing/artist2d
import ellipse/aseprite
import ellipse/asepriteTexture
import ellipse/platform/video

const EnforcedColors: seq[chroma.Color] = @[
  color(0, 0, 0), color(1, 0, 0), color(0, 0, 1), color(1, 1, 1)]

func pixel(pixels: seq[ColorRGBX]; width, x, y: int): ColorRGBX =
  pixels[y * width + x]

proc checkPixel(pixels: seq[ColorRGBX]; width, x, y: int;
                r, g, b: int) =
  let got = pixels.pixel(width, x, y)
  if abs(int(got.r) - r) > 2 or abs(int(got.g) - g) > 2 or
      abs(int(got.b) - b) > 2:
    echo "pixel (", x, ", ", y, ") got (", int(got.r), ", ", int(got.g),
      ", ", int(got.b), ") expected (", r, ", ", g, ", ", b, ")"
  check abs(int(got.r) - r) <= 2
  check abs(int(got.g) - g) <= 2
  check abs(int(got.b) - b) <= 2

suite "nearest palette color (cpu mirror of the shaders)":
  test "empty and single palettes":
    let ink = color(0.9'f32, 0.1, 0.05, 0.5)
    check nearestPaletteColorIndex(newSeq[chroma.Color](), ink) == -1
    check nearestPaletteColor(newSeq[chroma.Color](), ink) == ink
    let single = @[color(0'f32, 1, 0)]
    check nearestPaletteColorIndex(single, ink) == 0
    check nearestPaletteColor(single, ink) == color(0, 1, 0, 0.5)

  test "palette colors are exact fixed points, alpha preserved":
    for ink in EnforcedColors:
      check nearestPaletteColor(EnforcedColors, ink) == ink
    let translucent = color(0.9'f32, 0.1, 0.05, 0.5)
    check nearestPaletteColor(EnforcedColors, translucent) ==
      color(1, 0, 0, 0.5)
    let invisible = color(0.9'f32, 0.1, 0.05, 0)
    check nearestPaletteColor(EnforcedColors, invisible).a == 0'f32

  test "any number of entries":
    var big: seq[chroma.Color]
    for i in 0 ..< 128:
      big.add color(float32(i * 2 mod 256) / 255'f32,
                    float32(i * 3 mod 256) / 255'f32,
                    float32(i * 5 mod 256) / 255'f32)
    let ink = color(0.25'f32, 0.5, 0.75)
    let index = nearestPaletteColorIndex(big, ink)
    check index >= 0 and index < big.len
    check nearestPaletteColor(big, ink).rgb == big[index].rgb
    for candidate in big:
      check nearestPaletteColor(big, candidate) == candidate

suite "palette enforcement (gpu)":
  test "shapes, sprites, tints, clears and indexed aseprite textures":
    doAssert initEllipseVideo(offscreen = true), $getError()
    defer: sdl3.quit()
    let artist = createArtist2D(nil)
    defer: artist.close()
    let canvas = artist.createCanvas(8, 4)
    defer: artist.destroyCanvas(canvas)

    template frame(body: untyped): untyped =
      artist.beginCanvasFrame(canvas, Transparent2D, vec2(8, 4), vec2(0, 0))
      body
      artist.endFrame()
      artist.readPixels(canvas)

    let offPalette = color(200'f32 / 255, 30'f32 / 255, 20'f32 / 255)

    # unenforced baseline: the color passes through
    var pixels = frame:
      artist.fillRect(rect(0, 0, 2, 2), offPalette)
    pixels.checkPixel(8, 0, 0, 200, 30, 20)

    artist.setPalette(EnforcedColors)
    check artist.paletteActive
    check artist.enforcedPalette == EnforcedColors

    # SDF shape path snaps
    pixels = frame:
      artist.fillRect(rect(0, 0, 2, 2), offPalette)
    pixels.checkPixel(8, 0, 0, 255, 0, 0)

    # sprite texels snap (basic shader)
    let tex = artist.createTexture(2, 1,
      [rgba(200, 30, 20, 255), rgba(10, 10, 210, 255)], Nearest)
    defer: artist.destroyTexture(tex)
    pixels = frame:
      artist.draw(tex.sprite(rect(0, 0, 2, 1)), rect(2, 0, 2, 1))
    pixels.checkPixel(8, 2, 0, 255, 0, 0)
    pixels.checkPixel(8, 3, 0, 0, 0, 255)

    # tinted sprite: the texel*tint product snaps, not just texels
    # (white texel alone would stay white; the off-palette tint alone
    # is not a palette color either -- only their product snaps it)
    let whiteTex = artist.createTexture(1, 1,
      [rgba(255, 255, 255, 255)], Nearest)
    defer: artist.destroyTexture(whiteTex)
    pixels = frame:
      artist.draw(whiteTex, rect(2, 0, 1, 1),
        DrawOptions(tint: some(offPalette)))
    pixels.checkPixel(8, 2, 0, 255, 0, 0)

    # translucent shape: straight color snaps, alpha (coverage) stays
    pixels = frame:
      artist.fillRect(rect(4, 0, 2, 2), color(offPalette.r, offPalette.g,
                                              offPalette.b, 0.5'f32))
    pixels.checkPixel(8, 4, 0, 128, 0, 0)

    # clear colors snap too
    artist.beginCanvasFrame(canvas, offPalette, vec2(8, 4), vec2(0, 0))
    artist.endFrame()
    pixels = artist.readPixels(canvas)
    pixels.checkPixel(8, 0, 0, 255, 0, 0)
    pixels.checkPixel(8, 7, 3, 255, 0, 0)

    # indexed aseprite texture: source indices render through the
    # embedded palette, then snap to the enforced palette
    let sprite = AsepriteFile(
      path: "manual.aseprite", width: 4, height: 1, colorDepth: AsepriteColorDepth.Indexed,
      transparentIndex: 0,
      palette: AsepritePalette(entries: @[
        AsepriteColor(r: 0, g: 0, b: 0, a: 0, name: "Transparent"),
        AsepriteColor(r: 200, g: 30, b: 20, a: 255, name: "Brick"),
        AsepriteColor(r: 10, g: 10, b: 210, a: 255, name: "Blueish")]),
      layers: @[AsepriteLayer(flags: 1, layerType: AsepriteLayerType.Normal, opacity: 255)],
      frames: @[AsepriteFrame(cels: @[AsepriteCel(
        layerIndex: 0, x: 0, y: 0, opacity: 255, celType: AsepriteCelType.RawImage,
        width: 4, height: 1, pixels: @[0'u8, 1, 2, 1])])])
    let spriteTex = artist.toTexture(sprite, 0, Nearest)
    defer: artist.destroyTexture(spriteTex)
    pixels = frame:
      artist.draw(spriteTex, rect(0, 2, 4, 1))
    pixels.checkPixel(8, 0, 2, 0, 0, 0)
    pixels.checkPixel(8, 1, 2, 255, 0, 0)
    pixels.checkPixel(8, 2, 2, 0, 0, 255)
    pixels.checkPixel(8, 3, 2, 255, 0, 0)

    # and the CPU sampling API agrees with what was painted
    let enforcedAseprite = @[
      AsepriteColor(r: 0, g: 0, b: 0, a: 255),
      AsepriteColor(r: 255, g: 0, b: 0, a: 255),
      AsepriteColor(r: 0, g: 0, b: 255, a: 255),
      AsepriteColor(r: 255, g: 255, b: 255, a: 255)]
    check sprite.renderFrameIndices(0) == @[-1, 1, 2, 1]
    check sprite.paletteIndexRemap(enforcedAseprite) == @[-1, 1, 2]
    let brick = sprite.sampleFramePixel(1, 0, 0, enforcedAseprite)
    check brick.index == 1
    check brick.paletteIndex == 1
    check brick.enforcedColor.r == 255 and brick.enforcedColor.g == 0
    check brick.enforcedColor.b == 0

    # a one-color palette snaps everything opaque to it
    artist.setPalette(@[color(0'f32, 1, 0)])
    pixels = frame:
      artist.fillRect(rect(0, 0, 2, 2), offPalette)
    pixels.checkPixel(8, 0, 0, 0, 255, 0)

    # clearing restores pass-through
    artist.clearPalette()
    check not artist.paletteActive
    pixels = frame:
      artist.fillRect(rect(0, 0, 2, 2), offPalette)
    pixels.checkPixel(8, 0, 0, 200, 30, 20)
