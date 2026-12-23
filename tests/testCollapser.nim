import std/[options, os, sequtils, sets, unittest]
import sdl3
import bumpy
import ellipse/ui/widgets
import ellipse/platform/video

var view = rect(0, 0, 640, 400)

type Harness = object
  ui: WidgetUi
  pointer: Vec2
  artist: Artist2D
  canvas: Canvas

var nowNs: int64
var collapserOpen = false
var comboSel = 0

proc collapserBody(): WidgetNode =
  currentUi().gui.build:
    box(widgetId("collapser/bodybox"), id = widgetId("collapser/bodybox"),
        width = 200'px, height = 40'px):
      fill(theme.field)

proc frame(h: var Harness; input: WidgetInput) =
  nowNs += 16_666_667
  h.ui.gui.runtime.flashes.setLen(0)
  h.ui.beginWidgets(view, view, input)
  let tree = h.ui.build:
    column(gap = 8'px, align = AlignStart):
      Collapser(widgetId("collapser/header"), "Section", collapserOpen,
                250'f32, collapserBody)
      ComboBox(widgetId("collapser/combo"), "collapser/combo",
               ["One", "Two"], comboSel, width = 250'f32)
  if h.artist != nil:
    h.artist.beginFrame()
    discard h.ui.gui.renderDamage(h.artist, h.canvas, tree, some(h.ui.theme.background))
    h.artist.endFrame()
  else:
    h.ui.gui.resolveOnly(tree)

proc idle(h: var Harness) =
  h.frame(WidgetInput(pointer: h.pointer))

proc centre(h: Harness; key: string): Vec2 =
  let bounds = h.ui.gui.widgetBounds(widgetId(key))
  doAssert bounds.isSome, "no bounds for " & key
  bounds.get.xy + bounds.get.wh * 0.5'f32

proc click(h: var Harness; key: string) =
  let point = h.centre(key)
  h.pointer = point
  h.frame(WidgetInput(pointer: point, pressed: some(point), held: true))
  h.frame(WidgetInput(pointer: point))

proc settle(h: var Harness) =
  for i in 0 ..< 240:
    h.idle()
    if h.ui.gui.nextWake().isNone and not h.ui.gui.frameWanted(): break

proc start(): Harness =
  nowNs = 0
  collapserOpen = false
  comboSel = 0
  result.ui = newWidgetUi()
  result.ui.theme = darkWidgets()
  result.ui.gui.runtime.clock.source = proc(): int64 = nowNs
  result.ui.gui.debug = true
  result.pointer = vec2(-1, -1)

suite "collapser":
  test "catalog registration":
    let (found, collapser) = findWidget("Collapser")
    check found
    check collapser.category == "controls"
    check "Toggled" in collapser.events
    check "open" in collapser.params.mapIt(it.name)

  test "header toggles open and body follows":
    var h = start()
    h.idle()
    h.settle()
    check h.ui.gui.widgetBounds(widgetId("collapser/header")).isSome
    check h.ui.gui.widgetBounds(widgetId("collapser/bodybox")).isNone
    h.click("collapser/header")
    h.settle()
    check collapserOpen
    check h.ui.gui.widgetBounds(widgetId("collapser/bodybox")).isSome
    h.click("collapser/header")
    h.settle()
    check not collapserOpen
    check h.ui.gui.widgetBounds(widgetId("collapser/bodybox")).isNone

  test "paint: distinct fill vs combobox, triangle vertically centred":
    doAssert initEllipseVideo(offscreen = true), $getError()
    defer: sdl3.quit()
    var h = start()
    h.artist = createArtist2D(nil, vec2(640, 400))
    defer: h.artist.close()
    h.canvas = h.artist.createCanvas(640, 400)
    let fontsDir = currentSourcePath.parentDir / ".." / "assets/fonts"
    h.ui.font = h.artist.loadWidgetFontData(
      readFile(fontsDir / "inter/Inter-Regular.ttf"),
      [readFile(fontsDir / "dejavu/DejaVuSans-Symbols.ttf")],
      icons = [readFile(fontsDir / "lucide/lucide.ttf")])
    h.ui.gui.debug = false
    h.idle()
    h.settle()

    proc near(c: ColorRGBX; ink: chroma.Color; tol = 14'f32): bool =
      let d = proc(v: float32; b: uint8): float32 =
        abs(v * 255'f32 - b.float32)
      d(ink.r, c.r) <= tol and d(ink.g, c.g) <= tol and d(ink.b, c.b) <= tol

    proc probe(h: var Harness): tuple[header, combo: bumpy.Rect, inkPts: seq[Vec2]] =
      let pixels = h.artist.readPixels(h.canvas)
      result.header = h.ui.gui.widgetBounds(widgetId("collapser/header")).get
      result.combo = h.ui.gui.widgetBounds(widgetId("collapser/combo")).get
      proc px(x, y: float32): ColorRGBX =
        pixels[int(y) * 640 + int(x)]
      for y in 0 ..< int(result.header.h):
        for x in 8 ..< 24:
          let p = px(result.header.x + x.float32, result.header.y + y.float32)
          if near(p, h.ui.theme.muted, 40'f32) and
              not near(p, lerp(h.ui.theme.panel, h.ui.theme.accent, 0.14'f32), 40'f32):
            result.inkPts.add vec2(x.float32, y.float32)

    let closed = probe(h)
    let pixels1 = h.artist.readPixels(h.canvas)
    proc at(pixels: seq[ColorRGBX]; x, y: float32): ColorRGBX =
      pixels[int(y) * 640 + int(x)]
    let headerFill = at(pixels1, closed.header.x + closed.header.w - 6,
                        closed.header.y + closed.header.h / 2)
    let comboFill = at(pixels1, closed.combo.x + closed.combo.w - 30,
                       closed.combo.y + closed.combo.h / 2)
    let expected = lerp(h.ui.theme.panel, h.ui.theme.accent, 0.14'f32)
    check near(headerFill, expected)
    check not near(headerFill, h.ui.theme.field)
    check near(comboFill, h.ui.theme.field)
    # triangle ink in the left zone, centroid on the header midline
    let inkPts = closed.inkPts
    check inkPts.len >= 4
    var cy = 0'f32
    for p in inkPts:
      cy += p.y
    cy /= inkPts.len.float32
    check abs((closed.header.y + cy) -
      (closed.header.y + closed.header.h / 2)) < 2.5'f32

    # open state: same centred triangle, body painted below the header
    h.click("collapser/header")
    h.settle()
    check collapserOpen
    let opened = probe(h)
    check opened.inkPts.len >= 4
