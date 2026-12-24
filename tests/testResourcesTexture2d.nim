import std/[os, unittest]
import sdl3
import ellipse/drawing/artist2d
import ellipse/resources
import ellipse/platform/video

func pixel(pixels: seq[ColorRGBX]; width, x, y: int): ColorRGBX =
  pixels[y * width + x]

suite "Texture2D and sprites through ResourceManager":
  test "load sync and async, draw sprites, read back, unload":
    doAssert initEllipseVideo(offscreen = true), $getError()
    defer: sdl3.quit()
    let artist = createArtist2D(nil)
    defer: artist.close()
    let path = getTempDir() / ("ellipse-resources-sprite-" & $getCurrentProcessId() & ".ppm")
    writeFile(path, "P6\n3 1\n255\n\xff\0\0\0\xff\0\0\0\xff")
    defer: removeFile(path)
    var res = ResourceManager.init(artist)
    defer: discard res.close()
    let canvas = artist.createCanvas(4, 2)
    defer: artist.destroyCanvas(canvas)
    let tex = res.load(Texture2D, "hero", path, "filter=nearest")
    check tex.size == vec2(3, 1)
    check cast[pointer](res.get(Texture2D, "hero")) == cast[pointer](tex)
    check res.sprite("hero").region == rect(0, 0, 3, 1)
    check res.sprite("hero", rect(1, 0, 1, 1)).region == rect(1, 0, 1, 1)
    let h = res.loadAsync(Texture2D, "hero2", path, "filter=nearest")
    check res.wait(h, 5000)
    check h.get.size == vec2(3, 1)
    check res.sprite("hero2").region == rect(0, 0, 3, 1)
    var pack = resourcePack("sprites")
    pack.addTexture2D("hero3", path, Nearest)
    check res.loadPack(pack).ok
    check res.has("hero3")
    artist.beginFrame()
    artist.setTarget(canvas, some(Transparent2D))
    artist.draw(res.sprite("hero", rect(1, 0, 1, 1)), rect(0, 0, 2, 2))
    artist.draw(res.sprite("hero2"), rect(0, 1, 3, 1))
    artist.endFrame()
    let pixels = artist.readPixels(canvas)
    check pixels.pixel(4, 0, 0) == rgbx(0, 255, 0, 255)
    check pixels.pixel(4, 1, 0) == rgbx(0, 255, 0, 255)
    check pixels.pixel(4, 0, 1) == rgbx(255, 0, 0, 255)
    check pixels.pixel(4, 1, 1) == rgbx(0, 255, 0, 255)
    check pixels.pixel(4, 2, 1) == rgbx(0, 0, 255, 255)
    check res.unload("hero")
    check res.unload("hero2")
    check res.unloadPack("sprites").len == 0
    check not res.has("hero") and not res.has("hero2") and not res.has("hero3")
