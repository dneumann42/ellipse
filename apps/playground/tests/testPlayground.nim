## Playground test: state ops pure, widget clicks through the
## real PlaygroundApp frame (gallery harness pattern, trimmed),
## plus one offscreen paint proof with a screenshot dump.

import std/[os, unittest]
import sdl3
import ellipse/ui/widgets
import ellipse/platform/video
import playground/views

const view = rect(0, 0, 1280, 720)

type Harness = object
  ui: WidgetUi
  p: Playground
  pointer: Vec2
  artist: Artist2D
  canvas: Canvas

var nowNs: int64

proc frame(h: var Harness; input: WidgetInput) =
  nowNs += 16_666_667
  h.ui.gui.runtime.flashes.setLen(0)
  h.ui.beginWidgets(view, view, input)
  let tree = h.ui.build:
    PlaygroundApp(h.p)
  if h.artist != nil:
    h.artist.beginFrame()
    discard h.ui.gui.renderDamage(h.artist, h.canvas, tree,
                                  some(h.ui.theme.background))
    h.artist.endFrame()
  else:
    h.ui.gui.resolveOnly(tree)

proc idle(h: var Harness) =
  h.frame(WidgetInput(pointer: h.pointer))

proc settle(h: var Harness) =
  for i in 0 ..< 240:
    h.idle()
    if h.ui.gui.nextWake().isNone and not h.ui.gui.frameWanted(): break

proc center(h: Harness; key: string): Vec2 =
  let bounds = h.ui.gui.widgetBounds(widgetId(key))
  doAssert bounds.isSome, "no bounds for " & key
  bounds.get.xy + bounds.get.wh * 0.5'f32

proc click(h: var Harness; key: string) =
  let point = h.center(key)
  h.pointer = point
  h.frame(WidgetInput(pointer: point, pressed: some(point), held: true))
  h.frame(WidgetInput(pointer: point))

proc replaceField(h: var Harness; key, text: string) =
  h.click(key)
  h.settle()
  h.frame(WidgetInput(pointer: h.pointer,
    keys: @[KeyEvent(kind: Home), KeyEvent(kind: End, shift: true),
            KeyEvent(kind: Text, text: text)]))
  h.settle()

proc startHarness(): Harness =
  nowNs = 0
  result.p = initPlayground()
  result.ui = newWidgetUi()
  result.ui.gui.runtime.clock.source = proc(): int64 = nowNs
  result.ui.gui.debug = true
  result.pointer = vec2(-1, -1)

suite "playground state":
  test "counter ops follow the step size":
    var p = initPlayground()
    check p.count.value == 0
    check p.tab.value == 0
    p.incByStep()
    check p.count.value == 1
    p.stepSize := 3.0
    p.incByStep()
    check p.count.value == 4
    p.decByStep()
    check p.count.value == 1
    p.resetCount()
    check p.count.value == 0
    p.stepSize := 2.5
    p.incByStep()
    check p.count.value == 2 ## int truncation, like the old playground
    check not p.starred.value
    p.toggleStar()
    check p.starred.value

suite "playground widgets":
  test "counter buttons drive the shared count":
    var h = startHarness()
    h.idle()
    h.settle()
    doAssert h.ui.gui.widgetBounds(widgetId("pg/inc")).isSome
    doAssert h.ui.gui.widgetBounds(widgetId("pg/dec")).isSome
    doAssert h.ui.gui.widgetBounds(widgetId("pg/reset")).isSome
    h.click("pg/inc")
    h.settle()
    check h.p.count.value == 1
    h.click("pg/inc")
    h.settle()
    check h.p.count.value == 2
    h.click("pg/dec")
    h.settle()
    check h.p.count.value == 1
    h.click("pg/reset")
    h.settle()
    check h.p.count.value == 0

  test "the enabled switch disables the counter buttons":
    var h = startHarness()
    h.idle()
    h.settle()
    h.click("pg/tabs/2")
    h.settle()
    check h.p.tab.value == 2
    h.click("pg/enabled")
    h.settle()
    check not h.p.enabled.value
    h.click("pg/tabs/0")
    h.settle()
    h.click("pg/inc")
    h.settle()
    check h.p.count.value == 0

  test "typography fields bind to state":
    var h = startHarness()
    h.idle()
    h.settle()
    h.click("pg/tabs/1")
    h.settle()
    check h.p.tab.value == 1
    h.replaceField("pg/word", "hello playground")
    check h.p.word.value == "hello playground"
    check h.p.showScale.value
    h.click("pg/show-scale")
    h.settle()
    check not h.p.showScale.value

  test "widgets pane toggles star and accent":
    var h = startHarness()
    h.idle()
    h.settle()
    h.click("pg/tabs/2")
    h.settle()
    h.click("pg/star")
    h.settle()
    check h.p.starred.value
    h.click("pg/accent")
    h.settle()
    doAssert h.ui.gui.widgetBounds(widgetId("pg/accent/1")).isSome
    h.click("pg/accent/1")
    h.settle()
    check h.p.accent.value == 1

  test "playground paints offscreen":
    doAssert initEllipseVideo(offscreen = true), $getError()
    defer: sdl3.quit()
    var h = startHarness()
    h.artist = createArtist2D(nil, vec2(1280, 720))
    defer: h.artist.close()
    h.canvas = h.artist.createCanvas(1280, 720)
    h.ui.font = h.artist.loadWidgetFontData(
      readFile(currentSourcePath.parentDir / ".." / ".." / ".." /
        "assets/fonts/inter/Inter-Regular.ttf"),
      [readFile(currentSourcePath.parentDir / ".." / ".." / ".." /
        "assets/fonts/dejavu/DejaVuSans-Symbols.ttf")],
      icons = [readFile(currentSourcePath.parentDir / ".." / ".." / ".." /
        "assets/fonts/lucide/lucide.ttf")])
    h.ui.gui.debug = false
    h.ui.gui.damageAll()
    h.idle()
    h.settle()
    h.ui.gui.damageAll()
    h.idle()
    let pixels = h.artist.readPixels(h.canvas)
    var raw = newString(pixels.len * 4)
    for i, px in pixels:
      raw[i * 4] = char(px.r)
      raw[i * 4 + 1] = char(px.g)
      raw[i * 4 + 2] = char(px.b)
      raw[i * 4 + 3] = char(px.a)
    writeFile("/tmp/opencode/playground.rgba", raw)
    var nonBg = 0
    for px in pixels:
      if px != pixels[0]:
        inc nonBg
    check nonBg > 10000
    doAssert h.ui.gui.widgetBounds(widgetId("pg/tabs/0")).isSome
    doAssert h.ui.gui.widgetBounds(widgetId("pg/inc")).isSome
