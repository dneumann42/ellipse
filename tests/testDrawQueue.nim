import std/[os, unittest]
import ellipse/ui/gui
import ellipse/platform/video
from sdl3 import initSubSystem, INIT_VIDEO, getError, quit

func destinations(queue: DrawQueue; state: LayoutState): seq[tuple[index: int, bounds: Rect]] =
  for entry in queue.resolvedDraws(state):
    result.add entry

suite "UI draw queue":
  test "queued geometry resolves against final layout in painter order":
    var state: LayoutState
    var queue: DrawQueue
    state.beginFrame(rect(10, 20, 100, 30))
    let a = state.box("A", width = 20'px).withSizing(grow = 1)
    let b = state.box("B", width = 20'px)
    queue.enqueue(a, PaintRect(fill: white2D))
    queue.enqueue(a.id, OutlineRect(stroke: white2D, area: insetArea(1, 2, 3, 4)))
    queue.enqueue(b, PaintEllipse(fill: white2D,
      area: DrawArea(x: 0.25, y: 0.5, width: 0.5, height: 0.5)))
    queue.enqueue(rect(0, 0, 10, 10), PaintRect(fill: white2D,
      area: localArea(rect(2, 3, 4, 5))))
    queue.enqueue(rect(0, 0, 10, 10), OutlineRect(stroke: white2D))
    queue.enqueue(a, PaintRect(fill: white2D))
    check queue.len == 6
    case queue[2]
    of PaintEllipse(fill): check fill == white2D
    else: check false
    expect ValueError:
      discard queue.destinations(state)
    let tree = row([a, b])
    discard state.resolve(tree)
    check queue.destinations(state) == @[
      (0, rect(10, 20, 80, 30)), (1, rect(11, 22, 76, 24)),
      (2, rect(95, 35, 10, 15)), (3, rect(2, 3, 4, 5)),
      (4, rect(0, 0, 10, 10)), (5, rect(10, 20, 80, 30))]
    discard state.resolve(tree, rect(10, 20, 200, 30))
    check queue.destinations(state)[0].bounds.w == 180
    state.beginFrame()
    expect ValueError:
      discard queue.destinations(state)

  test "missing widgets and empty areas are skipped without reordering other commands":
    var state: LayoutState
    var queue: DrawQueue
    let visible = state.box("visible", width = 10)
    let empty = state.box("empty")
    let excluded = state.box("excluded")
    queue.enqueue(excluded, PaintRect(fill: white2D))
    queue.enqueue(visible, PaintRect(fill: white2D, area: insetArea(6, 0, 6, 0)))
    queue.enqueue(empty, PaintRect(fill: white2D))
    queue.enqueue(visible, PaintRect(fill: white2D))
    discard state.resolve(row([visible, empty]), rect(0, 0, 20, 10))
    check queue.destinations(state) == @[(3, rect(0, 0, 10, 10))]
    queue.clear()
    check queue.len == 0
    check queue.destinations(state).len == 0
    state.beginFrame()
    queue.enqueue(rect(1, 2, 3, 4), PaintCircle(fill: white2D))
    check queue.destinations(state) == @[(0, rect(1, 2, 3, 4))]
    expect ValueError:
      queue.enqueue(box("no ID"), PaintRect(fill: white2D))

  test "custom painters receive final areas, options, and queue order":
    var state: LayoutState
    var queue: DrawQueue
    let item = state.box(1)
    var calls: seq[tuple[bounds: Rect, rotation: float32]]
    let record = proc(artist: Artist2D; bounds: Rect; options: DrawOptions) =
      calls.add (bounds, options.rotation)
    queue.enqueue(item, CustomDraw(paint: record, options: DrawOptions(rotation: 1)))
    queue.enqueue(item, CustomDraw(paint: record, area: insetArea(1, 1, 1, 1)))
    queue.enqueue(item, CustomDraw())
    discard state.resolve(item, rect(5, 6, 30, 40))
    queue.submit(state, nil)
    check calls == @[(rect(5, 6, 30, 40), 1'f32), (rect(6, 7, 28, 38), 0'f32)]

  test "a soft shadow placement reaches past its panel":
    var state: LayoutState
    var queue: DrawQueue
    state.beginFrame(rect(0, 0, 200, 200))
    queue.enqueue(rect(20, 20, 40, 30), PaintRoundedShadow(
      shadowFill: color(0, 0, 0, 0.3), shadowRadius: 6, shadowBlur: 10,
      shadowOffset: vec2(0, 5)))
    queue.place(state)
    let reach = 10'f32 * 3 + 4
    check queue.placement(0).visible
    check queue.placement(0).area == rect(20, 20, 40, 30)
    check queue.placement(0).extent ==
      rect(20 - reach, 25 - reach, 40 + 2 * reach, 30 + 2 * reach)
    queue.clipPlacements(rect(0, 0, 30, 200))
    check queue.placement(0).visible
    check queue.placement(0).extent == rect(0, 0, 30, 89)
    queue.clipPlacements(rect(150, 150, 10, 10))
    check not queue.placement(0).visible

  test "an inserted background replays before the content already queued":
    var state: LayoutState
    var queue: DrawQueue
    state.beginFrame(rect(0, 0, 200, 30))
    let bg = state.box("bg", width = 100'px, height = 30'px)
    let a = state.box("a", width = 20'px, height = 30'px)
    let b = state.box("b", width = 20'px, height = 30'px)
    queue.enqueue(a, PaintRect(fill: color(1, 0, 0)))        ## content
    queue.addChild(7)                                          ## a child region
    queue.enqueue(b, PaintRect(fill: color(0, 1, 0)))        ## later content
    queue.insert(0, bg.id, PaintRect(fill: color(0, 0, 1)))  ## background, late
    check queue.len == 3
    var order: seq[tuple[kind: DrawItemKind, index: int]]
    for item in queue.items: order.add item
    check order == @[(CommandItem, 0), (CommandItem, 1),
                     (ChildItem, 7), (CommandItem, 2)]
    discard state.resolve(row([bg, a, b]))
    check queue.destinations(state) == @[
      (0, rect(0, 0, 100, 30)), (1, rect(100, 0, 20, 30)),
      (2, rect(120, 0, 20, 30))]
    ## Inserting into an empty queue and past the end appends.
    var empty: DrawQueue
    empty.insert(5, bg.id, PaintRect(fill: color(0, 0, 1)))
    check empty.len == 1
    check empty.destinations(state)[0] == (0, rect(0, 0, 100, 30))

suite "GUI frames":
  test "build and paint resolve against final bounds and reset between frames":
    var gui: Gui
    let key = widgetId("save")
    var painted: seq[Rect]
    let record = CustomDraw(paint: proc(artist: Artist2D; bounds: Rect; options: DrawOptions) =
      painted.add bounds)
    expect ValueError:
      gui.paint(key, record)
    gui.beginFrame(rect(0, 0, 100, 30))
    let button = gui.build:
      box("Save", width = 30'px, id = key)
    let tree = gui.build:
      row:
        button
        box("Details", grow = 1)
    check gui.widgetSize(key).get == (30'f32, 0'f32)
    gui.paint(button, record)
    gui.render(nil, tree)
    check painted == @[rect(0, 0, 30, 30)]
    check gui.widgetBounds(key).get == painted[0]
    expect ValueError:
      gui.render(nil, tree)
    gui.beginFrame(rect(0, 0, 150, 40))
    let next = gui.build:
      row:
        box("Save", grow = 1, id = key)
    gui.render(nil, next)
    check gui.widgetBounds(key).get == rect(0, 0, 150, 40)
    check painted.len == 1

  test "inline painting and reusable widgets preserve declaration order":
    proc button(gui: var Gui; label: string; record: DrawCommand): LayoutNode[string] =
      gui.build:
        box(label, width = 30'px, id = widgetId(label)):
          record

    var gui: Gui
    var calls: seq[tuple[bounds: Rect, rotation: float32]]
    let record = proc(artist: Artist2D; bounds: Rect; options: DrawOptions) =
      calls.add (bounds, options.rotation)
    gui.beginFrame(rect(10, 20, 100, 30))
    let tree = gui.build:
      row(gap = 5'px):
        gui.button("Save", CustomDraw(paint: record))
        box("Preview", grow = 1):
          let inset = insetArea(1, 2, 3, 4)
          for layer in 0 .. 2:
            if layer > 0:
              CustomDraw(paint: record, area: inset,
                options: DrawOptions(rotation: layer.float32))
    check calls.len == 0
    gui.render(nil, tree)
    check calls == @[(rect(10, 20, 30, 30), 0'f32),
                     (rect(46, 22, 61, 24), 1'f32),
                     (rect(46, 22, 61, 24), 2'f32)]


proc testRenderer() =
  doAssert initEllipseVideo(offscreen = true), $getError()
  defer: sdl3.quit()
  let artist = createArtist2D(nil)
  defer: artist.close()
  let target = artist.createCanvas(96, 64)
  let source = artist.createCanvas(4, 4)
  let texture = artist.createTexture(1, 1, [rgba(0, 0, 255, 255)])
  let sprite = texture.sprite(rect(0, 0, 1, 1))
  let triangle = [vec2(0, 0), vec2(1, 0), vec2(0, 1)]
  let green = color(0, 1, 0)
  let red = color(1, 0, 0)
  var state: LayoutState
  var queue: DrawQueue
  let widget = state.box(1)
  queue.enqueue(widget, PaintRect(fill: red))
  queue.enqueue(widget, BlitTexture(texture: texture, area: localArea(rect(4, 4, 8, 8))))
  queue.enqueue(widget, BlitSprite(sprite: sprite, area: localArea(rect(12, 4, 8, 8))))
  queue.enqueue(widget, BlitCanvas(canvas: source, area: localArea(rect(20, 4, 8, 8))))
  queue.enqueue(widget, PaintRoundedRect(roundedFill: green, radius: 2,
    area: localArea(rect(4, 16, 8, 8))))
  queue.enqueue(widget, PaintEllipse(fill: green, area: localArea(rect(12, 16, 8, 8))))
  queue.enqueue(widget, PaintCircle(fill: green, area: localArea(rect(20, 16, 8, 8))))
  queue.enqueue(widget, PaintArc(arcFill: green, startAngle: 0, sweepAngle: 1.57,
    area: localArea(rect(28, 16, 8, 8))))
  queue.enqueue(widget, PaintTriangle(corners: triangle, triangleColor: green,
    area: localArea(rect(36, 16, 8, 8))))
  queue.enqueue(widget, PaintPolygon(points: @triangle, pathColor: green,
    area: localArea(rect(44, 16, 8, 8))))
  queue.enqueue(widget, PaintMesh(
    vertices: @[Vertex2D(position: triangle[0], color: green),
                Vertex2D(position: triangle[1], color: green),
                Vertex2D(position: triangle[2], color: green)],
    indices: @[0'u32, 1, 2], area: localArea(rect(52, 16, 8, 8))))
  let outline = localArea(rect(4, 32, 8, 8))
  queue.enqueue(widget, OutlineRect(stroke: green, area: outline))
  queue.enqueue(widget, OutlineRoundedRect(roundedStroke: green, cornerRadius: 2, area: outline))
  queue.enqueue(widget, OutlineEllipse(stroke: green, area: outline))
  queue.enqueue(widget, OutlineCircle(stroke: green, area: outline))
  queue.enqueue(widget, OutlineArc(arcStroke: green, strokeSweep: 1.57, area: outline))
  queue.enqueue(widget, PaintLine(lineFrom: vec2(0, 0.5), lineTo: vec2(1, 0.5),
    lineColor: green, area: outline))
  queue.enqueue(widget, OutlineTriangle(corners: triangle, triangleColor: green, area: outline))
  queue.enqueue(widget, OutlinePolygon(points: @triangle, pathColor: green, area: outline))
  queue.enqueue(widget, PaintPolyline(points: @triangle, pathColor: green, area: outline))
  discard state.resolve(widget, rect(0, 0, 96, 64))

  artist.beginFrame()
  artist.setTarget(source, some(green))
  artist.setTarget(target, some(Transparent2D))
  queue.submit(state, artist)
  artist.endFrame()
  let pixels = artist.readPixels(target)
  doAssert pixels[0] == rgbx(255, 0, 0, 255)
  doAssert pixels[6 * 96 + 6] == rgbx(0, 0, 255, 255)
  doAssert pixels[6 * 96 + 14] == rgbx(0, 0, 255, 255)
  doAssert pixels[6 * 96 + 22] == rgbx(0, 255, 0, 255)
  for x in [8, 16, 24, 33, 37, 45, 53]:
    doAssert pixels[21 * 96 + x] == rgbx(0, 255, 0, 255), $x
  queue.clear()
  for i in 0 ..< 100_000:
    queue.enqueue(widget, PaintRect(fill: white2D,
      area: localArea(rect(float32(i mod 96), float32((i div 96) mod 64), 1, 1))))
  artist.beginFrame()
  artist.setTarget(target, some(Transparent2D))
  queue.submit(state, artist)
  artist.endFrame()
  doAssert artist.lastFrameStats == FrameStats(draws: 1, uploads: 1, passes: 1)
  var gui: Gui
  let id = widgetId("offscreen/card")
  gui.beginFrame(rect(0, 0, 96, 64))
  let tree = gui.build:
    row(gap = 8'px):
      box("margin", width = 16'px)
      box("card", id = id, grow = 1):
        PaintRect(fill: green)
  artist.beginFrame()
  artist.setTarget(target, some(Transparent2D))
  gui.render(artist, tree)
  artist.endFrame()
  let guiPixels = artist.readPixels(target)
  doAssert guiPixels[23] == rgbx(0, 0, 0, 0)
  doAssert guiPixels[24] == rgbx(0, 255, 0, 255)
  echo "GPU draw queue and GUI tests passed (100,000 rectangles in one draw)"

if "--gpu" in commandLineParams():
  testRenderer()
