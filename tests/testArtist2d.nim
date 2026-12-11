import std/[monotimes, os, strformat, times]
import ellipse/drawing/artist2d/drawing
import sdl3

proc testScaling() =
  let logical = vec2(1280, 720)
  # The default is Fit: letterboxed, the whole logical frame visible.
  let fittedWide = scalingTransform(logical, vec2(2000, 720))
  doAssert fittedWide.offset == vec2(360, 0)
  doAssert fittedWide.viewport == rect(360, 0, 1280, 720)
  let fittedTall = scalingTransform(logical, vec2(720, 1440))
  doAssert fittedTall.viewport == rect(0, 517.5, 720, 405)
  # FillCrop remains available explicitly and crops the overflow.
  let wide = scalingTransform(logical, vec2(2000, 720), FillCrop)
  doAssert wide.offset == vec2(0, -202.5)
  doAssert wide.viewport == rect(0, 0, 2000, 720)
  let tall = scalingTransform(logical, vec2(720, 1440), FillCrop)
  doAssert tall.offset == vec2(-920, 0)
  doAssert tall.toLogical(tall.toDrawable(vec2(600, 400))) == vec2(600, 400)
  let fitted = scalingTransform(logical, vec2(2560, 1600), Fit)
  doAssert fitted.viewport == rect(0, 80, 2560, 1440)
  doAssert fitted.windowToLogical(vec2(640, 400), logical, vec2(2560, 1600)).x == 640
  doAssert scalingTransform(logical, vec2(640, 360), IntegerFit).scale == vec2(0.5, 0.5)
  # A HUD pass stretches its window-sized logical frame over the whole
  # drawable: no bars, no cropping, whatever the game pass does.
  let hud = scalingTransform(vec2(800, 600), vec2(1600, 1200), Stretch)
  doAssert hud.offset == vec2(0, 0)
  doAssert hud.scale == vec2(2, 2)
  doAssert hud.viewport == rect(0, 0, 1600, 1200)

func pixel(pixels: seq[ColorRGBX]; width, x, y: int): ColorRGBX =
  pixels[y * width + x]

proc testRendering(artist: Artist2D; shaderCode: string) =
  let source = artist.createCanvas(16, 16)
  let scene = artist.createCanvas(64, 32, Nearest)
  let path = getTempDir() / ("ellipse-artist-atlas-" & $getCurrentProcessId() & ".ppm")
  writeFile(path, "P6\n3 1\n255\n\xff\0\0\0\xff\0\0\0\xff")
  defer: removeFile(path)
  let texture = artist.loadTexture(path)
  let shader = artist.createShader(shaderCode, fragmentParams = true)
  let red = color(1, 0, 0)
  let green = color(0, 1, 0)
  let blue = color(0, 0, 1)

  artist.beginFrame()
  artist.setTarget(source)
  artist.fillRect(rect(0, 0, 16, 16), color(1, 0, 0, 0.5))
  artist.fillRect(rect(0, 0, 8, 8), color(0, 0, 1, 0.5))
  var rejected = false
  try: artist.draw(source, vec2(0, 0))
  except SDLError: rejected = true
  doAssert rejected
  artist.setTarget(scene)
  artist.draw(source, rect(0, 0, 16, 16))
  artist.draw(texture.sprite(rect(1, 0, 1, 1)), rect(16, 0, 16, 16))
  artist.draw(texture, rect(32, 0, 12, 8),
    DrawOptions(flipX: true, tint: some(color(1, 1, 0.5)), filter: some(Nearest)))
  artist.fillRect(rect(48, 0, 8, 4), green,
    DrawOptions(rotation: 1.5707963, origin: some(vec2(0, 0))))
  var effect = DrawOptions(shader: shader)
  effect.params[0] = vec4(0.5, 0, 0, 1)
  artist.fillRect(rect(0, 16, 8, 8), red, effect)
  effect.params[0].x = 1
  artist.fillRect(rect(8, 16, 8, 8), red, effect)
  artist.fillPolygon(@[vec2(20, 16), vec2(32, 16), vec2(32, 20), vec2(24, 20),
                      vec2(24, 30), vec2(20, 30)], blue)
  rejected = false
  try:
    artist.fillPolygon(@[vec2(20, 16), vec2(30, 26), vec2(20, 26), vec2(30, 16)], red)
  except ValueError: rejected = true
  doAssert rejected
  artist.endFrame()

  let pixels = artist.readPixels(scene)
  doAssert pixels.pixel(64, 2, 2) == rgbx(64, 0, 128, 192)
  doAssert pixels.pixel(64, 10, 10) == rgbx(128, 0, 0, 128)
  for x in 16..31: doAssert pixels.pixel(64, x, 0) == rgbx(0, 255, 0, 255)
  doAssert pixels.pixel(64, 33, 1) == rgbx(0, 0, 128, 255)
  doAssert pixels.pixel(64, 42, 1) == rgbx(255, 0, 0, 255)
  doAssert pixels.pixel(64, 46, 6) == rgbx(0, 255, 0, 255)
  doAssert pixels.pixel(64, 51, 1) == rgbx(0, 0, 0, 0)
  doAssert pixels.pixel(64, 2, 20) == rgbx(128, 0, 0, 255)
  doAssert pixels.pixel(64, 10, 20) == rgbx(255, 0, 0, 255)
  doAssert pixels.pixel(64, 21, 28) == rgbx(0, 0, 255, 255)
  doAssert pixels.pixel(64, 27, 28) == rgbx(0, 0, 0, 0)

  artist.resize(source, 8, 4)
  doAssert source.size == vec2(8, 4)
  doAssert artist.readPixels(source).pixel(8, 7, 3) == rgbx(0, 0, 0, 0)
  artist.beginFrame()
  artist.setTarget(source)
  artist.fillCircle(circle(vec2(4, 2), 2), green)
  artist.setTarget(scene)
  artist.draw(source, rect(48, 16, 16, 8))
  artist.endFrame()
  let resized = artist.readPixels(scene)
  doAssert resized.pixel(64, 56, 20) == rgbx(0, 255, 0, 255)
  doAssert resized.pixel(64, 10, 20) == rgbx(255, 0, 0, 255)
  artist.destroyShader(shader)
  artist.destroyTexture(texture)
  artist.destroyCanvas(source)
  artist.destroyCanvas(scene)

proc testClipping(artist: Artist2D) =
  let canvas = artist.createCanvas(12, 8)
  defer: artist.destroyCanvas(canvas)
  artist.beginFrame()
  artist.setTarget(canvas, some(transparent2D))
  artist.setDrawClip(some(rect(-2, 1, 7, 4)))
  artist.fillRect(rect(0, 0, 12, 8), white2D)
  artist.setDrawClip(some(rect(8, 0, 0, 8)))
  artist.fillRect(rect(0, 0, 12, 8), white2D)
  artist.setDrawClip(none(typeof(rect(0, 0, 0, 0))))
  artist.fillRect(rect(10, 0, 2, 8), white2D)
  artist.endFrame()

  let pixels = artist.readPixels(canvas)
  doAssert pixels.pixel(12, 0, 1) == rgbx(255, 255, 255, 255)
  doAssert pixels.pixel(12, 4, 4) == rgbx(255, 255, 255, 255)
  doAssert pixels.pixel(12, 5, 4) == rgbx(0, 0, 0, 0)
  doAssert pixels.pixel(12, 8, 0) == rgbx(0, 0, 0, 0)
  doAssert pixels.pixel(12, 11, 0) == rgbx(255, 255, 255, 255)
  doAssert artist.lastFrameStats.draws == 2

proc testTypedDrawing(artist: Artist2D) =
  let canvas = artist.createCanvas(16, 16)
  defer: artist.destroyCanvas(canvas)
  let texture = artist.createTexture(1, 1, [rgba(200, 100, 50, 128)])
  defer: artist.destroyTexture(texture)

  artist.beginFrame()
  artist.setTarget(canvas, some(color(0, 1, 0, 0.25)))
  artist.endFrame()
  doAssert artist.readPixels(canvas).pixel(16, 15, 15) == rgbx(0, 64, 0, 64)

  artist.beginFrame()
  artist.setTarget(canvas, some(transparent2D))
  artist.draw(texture, rect(0, 0, 2, 2))
  let edge = segment(vec2(3, 1), vec2(7, 1))
  artist.drawLine(edge, color(0, 0, 1), 2)
  let disc = circle(vec2(11, 4), 3)
  artist.fillArc(disc, 0, float32(PI / 2), color(1, 0, 0))
  let green = color(0, 1, 0, 0.5)
  let triangle = [Vertex2D(position: vec2(0, 8), color: green),
    Vertex2D(position: vec2(8, 8), color: green),
    Vertex2D(position: vec2(0, 16), color: green)]
  artist.drawMesh(triangle, [0'u32, 1, 2])
  artist.endFrame()
  let pixels = artist.readPixels(canvas)
  doAssert pixels.pixel(16, 0, 0) == rgbx(100, 50, 25, 128)
  doAssert pixels.pixel(16, 4, 0) == rgbx(0, 0, 255, 255)
  doAssert pixels.pixel(16, 12, 5) == rgbx(255, 0, 0, 255)
  doAssert pixels.pixel(16, 10, 5) == rgbx(0, 0, 0, 0)
  doAssert pixels.pixel(16, 1, 9) == rgbx(0, 128, 0, 128)

proc benchmark(artist: Artist2D) =
  let canvas = artist.createCanvas(1024, 1024)
  let texture = artist.createTexture(2, 1, [rgba(255, 0, 0, 255), rgba(0, 255, 0, 255)])
  let sprites = [texture.sprite(rect(0, 0, 1, 1)), texture.sprite(rect(1, 0, 1, 1))]
  for atlas in [false, true]:
    var best = Inf
    for frame in 0..5:
      artist.beginFrame()
      artist.setTarget(canvas, some(transparent2D))
      let started = getMonoTime()
      for i in 0..<100_000:
        let area = rect(float32(i mod 1024), float32(i div 1024), 1, 1)
        if atlas: artist.draw(sprites[i mod 2], area)
        else: artist.fillRect(area, white2D)
      let elapsed = float64((getMonoTime() - started).inNanoseconds) / 1e6
      artist.endFrame()
      doAssert artist.lastFrameStats == FrameStats(draws: 1, uploads: 1, passes: 1)
      if frame > 0: best = min(best, elapsed)
    let workload = if atlas: "atlas sprites" else: "rectangles"
    echo &"100,000 {workload}: {best:.2f} ms best CPU queue time, 1 draw, 1 copy pass"
  artist.beginFrame()
  artist.setTarget(canvas)
  artist.draw(sprites[0], vec2(0, 0))
  artist.fillRect(rect(0, 0, 1, 1), white2D)
  artist.draw(sprites[1], vec2(0, 0))
  artist.endFrame()
  doAssert artist.lastFrameStats.draws == 3
  doAssert artist.readPixels(canvas).pixel(1024, 0, 0) == rgbx(0, 255, 0, 255)

proc testWindowVisibility() =
  let window = createWindow("Artist2D visibility test", 128, 72, 0)
  doAssert window != nil, $getError()
  defer: destroyWindow(window)
  let artist = createArtist2D(window)
  defer: artist.close()
  let canvas = artist.createCanvas(4, 4)
  doAssert hideWindow(window), $getError()
  artist.beginFrame()
  artist.fillRect(rect(0, 0, 1280, 720), white2D)
  artist.setTarget(canvas)
  artist.fillRect(rect(0, 0, 4, 4), white2D)
  artist.endFrame()
  doAssert artist.lastFrameStats == FrameStats(draws: 1, uploads: 1, passes: 1)
  doAssert artist.readPixels(canvas).pixel(4, 0, 0) == rgbx(255, 255, 255, 255)
  doAssert showWindow(window), $getError()
  artist.beginFrame()
  artist.draw(canvas, rect(0, 0, 1280, 720))
  artist.endFrame()
  doAssert artist.lastFrameStats == FrameStats(draws: 1, uploads: 1, passes: 1)
  # A HUD pass with its own logical size and scaling records a second
  # window pass over the game pass instead of inheriting its transform.
  doAssert artist.windowSize().x > 0 and artist.drawableSize().x > 0
  artist.beginFrame()
  artist.draw(canvas, rect(0, 0, 1280, 720))
  artist.setTarget(nil, none(chroma.Color), some(artist.windowSize()), some(Stretch))
  artist.fillRect(rect(0, 0, 128, 72), white2D)
  artist.endFrame()
  doAssert artist.lastFrameStats == FrameStats(draws: 2, uploads: 1, passes: 2)

proc main() =
  testScaling()
  doAssert initSubSystem(INIT_VIDEO), $getError()
  defer: sdl3.quit()
  let artist = createArtist2D(nil, debug = existsEnv("ELLIPSE_GPU_DEBUG"))
  defer: artist.close()
  testClipping(artist)
  testRendering(artist, readFile(paramStr(1)))
  testTypedDrawing(artist)
  benchmark(artist)
  testWindowVisibility()
when isMainModule:
  main()
