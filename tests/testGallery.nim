import std/[options, os, sets, strutils, unittest]
import sdl3
import ellipse/ui/widgets
import ellipse/gallery/views

const view = rect(0, 0, 1280, 720)

type Harness = object
  ui: WidgetUi
  g: Gallery
  pointer: Vec2
  artist: Artist2D
  canvas: Canvas

proc frame(h: var Harness; input: WidgetInput): HashSet[string] =
  h.ui.gui.runtime.flashes.setLen(0)
  h.ui.beginWidgets(view, view, input)
  let tree = h.ui.gui.build:
    GalleryApp(h.ui, h.g)
  if h.artist != nil:
    h.artist.beginFrame()
    discard h.ui.gui.renderDamage(h.artist, h.canvas, tree, some(h.ui.theme.background))
    h.artist.endFrame()
  else:
    h.ui.gui.resolveOnly(tree)
  for flash in h.ui.gui.runtime.flashes:
    if flash.reason != Descendant: result.incl flash.name
  if existsEnv("GALLERY_TRACE"):
    var trace: seq[string]
    for flash in h.ui.gui.runtime.flashes: trace.add flash.name & ":" & $flash.reason
    echo trace

proc idle(h: var Harness): HashSet[string] =
  h.frame(WidgetInput(pointer: h.pointer))

proc center(h: Harness; key: string): Vec2 =
  let bounds = h.ui.gui.widgetBounds(widgetId(key))
  doAssert bounds.isSome, "no bounds for " & key
  bounds.get.xy + bounds.get.wh * 0.5'f32

proc click(h: var Harness; key: string): HashSet[string] =
  let point = h.center(key)
  h.pointer = point
  result = h.frame(WidgetInput(pointer: point, pressed: some(point), held: true))
  for name in h.frame(WidgetInput(pointer: point)): result.incl name

proc typeText(h: var Harness; text: string): HashSet[string] =
  h.frame(WidgetInput(pointer: h.pointer, keys: @[KeyEvent(kind: Text, text: text)]))

proc settle(h: var Harness) =
  for i in 0 ..< 4:
    if not h.ui.gui.frameWanted(): break
    discard h.idle()

proc start(withGpu = false): Harness =
  result.g = initGallery()
  result.ui = WidgetUi()
  result.ui.gui.debug = true
  result.pointer = vec2(-1, -1)

proc shoot(h: var Harness; path: string) =
  if h.artist == nil: return
  h.ui.gui.damageAll()
  discard h.idle()
  let pixels = h.artist.readPixels(h.canvas)
  var raw = newString(pixels.len * 4)
  for i, p in pixels:
    raw[i * 4] = char(p.r)
    raw[i * 4 + 1] = char(p.g)
    raw[i * 4 + 2] = char(p.b)
    raw[i * 4 + 3] = char(p.a)
  writeFile(path, raw)

suite "gallery state":
  test "the shared counter re-runs only what shows it":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/1")
    h.settle()
    check h.g.page.value == Controls
    let ran = h.click("counter/plus")
    check h.g.count.value == 1
    check "Counter" in ran
    check "CountBadge" in ran
    check "Sidebar" notin ran
    check "OrderBadge" notin ran
    check "VsyncToggle" notin ran
    h.settle()
    let after = h.idle()
    check after.len == 0
    check not h.ui.gui.frameWanted()
    discard h.click("gallery/nav/0")
    h.settle()
    check h.g.activity.value[0].endsWith("Count changed to 1")

  test "hover touches one button and nothing else":
    var h = start()
    discard h.idle()
    h.settle()
    let target = h.center("gallery/nav/2")
    h.pointer = target
    let ran = h.frame(WidgetInput(pointer: target))
    check ran == toHashSet(["Button"])
    let still = h.frame(WidgetInput(pointer: target + vec2(3, 2)))
    check still.len == 0

  test "filtering, selecting and ordering keep every view in step":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/3")
    h.settle()
    discard h.click("data/filter")
    let typed = h.typeText("tape")
    h.settle()
    check h.g.filter.value == "tape"
    check "MatchCount" in typed or "InventoryTable" in typed
    check h.g.visibleItems(h.g.filter.value, h.g.category.value).len == 15
    let first = h.g.visibleItems("tape", 0)[0]
    discard h.click("data/inventory/row" & $0)
    h.settle()
    check h.g.selected.value == first
    let ordered = h.click("data/add")
    h.settle()
    check orderUnits(h.g.order.value) == 1
    check "OrderBadge" in ordered
    check "OrderSummary" in ordered
    check "CountBadge" notin ordered
    discard h.click("data/add")
    h.settle()
    check h.g.order.value.len == 1 and h.g.order.value[0].units == 2

  test "pressing and dragging elsewhere leaves the table alone":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/3")
    h.settle()
    discard h.idle()
    let table = h.ui.gui.widgetBounds(widgetId("data/inventory/scrollbar")).get
    let blank = vec2(table.x + table.w + 40, table.y + table.h + 40)
    h.pointer = blank
    discard h.frame(WidgetInput(pointer: blank))
    var ran = h.frame(WidgetInput(pointer: blank, pressed: some(blank), held: true))
    for step in 1 .. 6:
      let point = blank + vec2(step.float32 * 9, step.float32 * 4)
      for name in h.frame(WidgetInput(pointer: point, held: true)): ran.incl name
    for name in h.frame(WidgetInput(pointer: blank)): ran.incl name
    h.settle()
    check "InventoryTable" notin ran
    check "DataTable" notin ran
    check "ScrollPanel" notin ran

  test "dragging the table scrollbar scrolls only the table":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/3")
    h.settle()
    let track = h.ui.gui.widgetBounds(widgetId("data/inventory/scrollbar")).get
    let grab = vec2(track.x + track.w / 2, track.y + 8)
    h.pointer = grab
    var ran = h.frame(WidgetInput(pointer: grab, pressed: some(grab), held: true))
    for step in 1 .. 5:
      let point = grab + vec2(0, step.float32 * 20)
      for name in h.frame(WidgetInput(pointer: point, held: true)): ran.incl name
    check h.g.inventoryScroll.offset > 0
    let moved = h.g.inventoryScroll.offset
    discard h.frame(WidgetInput(pointer: grab + vec2(0, 100)))
    h.settle()
    let after = h.frame(WidgetInput(pointer: grab + vec2(0, 200)))
    check h.g.inventoryScroll.offset == moved
    check "DataTable" notin after
    check "Sidebar" notin ran
    check "OrderSummary" notin ran

  test "the wheel scrolls by moving boxes, not by re-running content":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/6")
    h.settle()
    discard h.idle()
    let view = h.ui.gui.widgetBounds(widgetId("scroll/page")).get
    let before = h.ui.gui.widgetBounds(widgetId("counter/plus")).get
    let inside = view.xy + vec2(view.w - 40, view.h / 2)
    h.pointer = inside
    discard h.frame(WidgetInput(pointer: inside))
    h.settle()
    let ran = h.frame(WidgetInput(pointer: inside, wheel: vec2(0, -3)))
    check h.g.pageScroll.offset == 144
    check "ScrollTrack" in ran
    check "ScrollContent" notin ran
    check "Counter" notin ran
    check "StarRow" notin ran
    h.settle()
    if existsEnv("GALLERY_TRACE"):
      for key in ["scroll/page", "scroll/star/0", "scroll/nested", "controls/vsync", "counter/plus"]:
        echo key, " ", h.ui.gui.widgetBounds(widgetId(key))
    let after = h.ui.gui.widgetBounds(widgetId("counter/plus")).get
    check after.y == before.y - 144
    check h.ui.gui.runtime.scrollMetrics(widgetId("scroll/page")).offset == 144

  test "clipped controls ignore the pointer and visible ones respond":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/6")
    h.settle()
    let view = h.ui.gui.widgetBounds(widgetId("scroll/page")).get
    let bottom = view.y + view.h
    let first = h.ui.gui.widgetBounds(widgetId("scroll/star/0")).get
    let needed = first.y + first.h / 2 - bottom
    let inside = view.xy + vec2(20, 20)
    h.pointer = inside
    discard h.frame(WidgetInput(pointer: inside, wheel: vec2(0, -needed / 48)))
    h.settle()
    let star = h.ui.gui.widgetBounds(widgetId("scroll/star/0")).get
    let target = 0
    let point = vec2(star.x + star.w / 2, bottom + 4)
    check star.y < bottom and star.y + star.h > bottom + 4
    check target >= 0
    let was = h.g.stars[target].value
    h.pointer = point
    var hiddenRan = h.frame(WidgetInput(pointer: point, pressed: some(point), held: true))
    for name in h.frame(WidgetInput(pointer: point)): hiddenRan.incl name
    h.settle()
    check h.g.stars[target].value == was
    check h.ui.gui.occluded(widgetId("scroll/star/" & $target), point)
    check "StarRow" notin hiddenRan
    let track = h.ui.gui.widgetBounds(widgetId("scroll/page/track")).get
    let grab = vec2(track.x + track.w / 2, track.y + 4)
    h.pointer = grab
    discard h.frame(WidgetInput(pointer: grab, pressed: some(grab), held: true))
    discard h.frame(WidgetInput(pointer: grab + vec2(0, track.h), held: true))
    discard h.frame(WidgetInput(pointer: grab + vec2(0, track.h)))
    h.settle()
    let metrics = h.ui.gui.runtime.scrollMetrics(widgetId("scroll/page"))
    check metrics.offset > 0
    check metrics.offset == metrics.content - metrics.page
    let last = h.g.stars.high
    let lastBounds = h.ui.gui.widgetBounds(widgetId("scroll/star/" & $last)).get
    check lastBounds.y + lastBounds.h <= view.y + view.h + 1
    let starred = h.g.stars[last].value
    let ran = h.click("scroll/star/" & $last)
    h.settle()
    check h.g.stars[last].value != starred
    check "StarRow" in ran
    check "StarCount" in ran
    check "ScrollContent" notin ran
    check "Counter" notin ran

  test "dialogs are watched state":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/5")
    h.settle()
    discard h.click("team/alert")
    h.settle()
    check h.g.dialog.value == AlertDialog
    discard h.click("dialog/accept")
    h.settle()
    check h.g.dialog.value == NoDialog
    check h.g.answer.value == "Alert acknowledged"
    discard h.click("team/add")
    h.settle()
    check h.g.dialog.value == MemberDialog
    discard h.click("dialog/accept")
    h.settle()
    check h.g.dialog.value == MemberDialog
    check h.g.form.value.tried
    check h.g.members.value.len == 0
    discard h.click("dialog/cancel")
    h.settle()
    check h.g.dialog.value == NoDialog

proc consistent(h: var Harness; what: string) =
  let partial = h.artist.readPixels(h.canvas)
  h.ui.gui.damageAll()
  discard h.idle()
  let full = h.artist.readPixels(h.canvas)
  let clock = rect(0, 0, 1280, 64)
  var differing = 0
  var x0, y0 = high(int)
  var x1, y1 = -1
  for i in 0 ..< min(partial.len, full.len):
    if partial[i] != full[i] and
        not clock.contains(vec2(float32(i mod 1280), float32(i div 1280))):
      inc differing
      let x = i mod 1280
      let y = i div 1280
      x0 = min(x0, x)
      y0 = min(y0, y)
      x1 = max(x1, x)
      y1 = max(y1, y)
  doAssert differing == 0, what & ": damage repaint differs from a full repaint in " &
    $differing & " pixels within " & $(x0, y0, x1, y1)

proc screenshots(directory: string) =
  doAssert initSubSystem(INIT_VIDEO), $getError()
  defer: sdl3.quit()
  var h = start()
  h.artist = createArtist2D(nil, vec2(1280, 720))
  defer: h.artist.close()
  h.canvas = h.artist.createCanvas(1280, 720)
  h.ui.font = h.artist.loadWidgetFontData(
    readFile(currentSourcePath.parentDir / ".." / "assets/fonts/inter/Inter-Regular.ttf"),
    [readFile(currentSourcePath.parentDir / ".." / "assets/fonts/dejavu/DejaVuSans-Symbols.ttf")])
  h.ui.gui.debug = false
  discard h.idle()
  h.settle()
  discard h.click("gallery/nav/1")
  discard h.click("counter/plus")
  discard h.click("counter/plus")
  h.settle()
  h.shoot(directory / "controls.rgba")
  discard h.click("gallery/nav/3")
  discard h.click("data/filter")
  discard h.typeText("tape")
  discard h.click("data/inventory/row0")
  discard h.click("data/add")
  h.settle()
  h.shoot(directory / "data.rgba")
  discard h.click("gallery/nav/0")
  h.settle()
  h.shoot(directory / "overview.rgba")
  discard h.click("gallery/nav/4")
  h.settle()
  h.shoot(directory / "live.rgba")
  discard h.click("gallery/nav/5")
  discard h.click("team/add")
  h.settle()
  h.shoot(directory / "team.rgba")
  discard h.click("dialog/cancel")
  discard h.click("gallery/nav/2")
  h.settle()
  h.shoot(directory / "text.rgba")
  discard h.click("gallery/nav/6")
  h.settle()
  let view = h.ui.gui.widgetBounds(widgetId("scroll/page")).get
  let inside = view.xy + vec2(view.w - 40, 40)
  h.pointer = inside
  for step in 0 ..< 8:
    discard h.frame(WidgetInput(pointer: inside, wheel: vec2(0, -1.7)))
    h.settle()
    h.consistent("scroll step " & $step)
  let nested = h.ui.gui.widgetBounds(widgetId("scroll/nested")).get
  let over = nested.xy + vec2(40, 40)
  h.pointer = over
  discard h.frame(WidgetInput(pointer: over, wheel: vec2(0, -2.2)))
  h.settle()
  h.consistent("nested scroll")
  check h.g.nestedScroll.offset > 0
  discard h.frame(WidgetInput(pointer: inside, wheel: vec2(0, 13.6)))
  discard h.frame(WidgetInput(pointer: inside, wheel: vec2(0, -11.3)))
  h.settle()
  h.consistent("scroll back")
  h.shoot(directory / "scroll.rgba")
  discard h.frame(WidgetInput(pointer: inside, wheel: vec2(0, -11)))
  h.settle()
  h.shoot(directory / "scroll2.rgba")
  discard h.frame(WidgetInput(pointer: inside, wheel: vec2(0, 22.3)))
  h.settle()
  discard h.click("controls/backend")
  h.settle()
  h.shoot(directory / "scroll3.rgba")
  echo "screenshots written to ", directory

let index = commandLineParams().find("--shots")
if index >= 0:
  screenshots(commandLineParams()[index + 1])
