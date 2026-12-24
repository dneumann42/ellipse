import std/[options, os, sets, strutils, tables, unittest]
import sdl3
import ellipse/ui/widgets
import gallery/views
import ellipse/platform/video

const View = rect(0, 0, 1280, 720)

type Harness = object
  ui: WidgetUi
  g: Gallery
  pointer: Vec2
  artist: Artist2D
  canvas: Canvas

var galleryNowNs: int64

proc frame(h: var Harness; input: WidgetInput): HashSet[string] =
  galleryNowNs += 16_666_667
  h.ui.gui.runtime.flashes.setLen(0)
  h.ui.beginWidgets(View, View, input)
  let tree = h.ui.build:
    GalleryApp( h.g)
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
  h.frame(WidgetInput(pointer: h.pointer, keys: @[Text(text: text)]))

proc settle(h: var Harness) =
  ## run frames (fake clock, 60fps) until nothing is pending - scroll
  ## springs and fades land here. A future wake counts as pending:
  ## frameWanted alone would call it idle between fake-clock ticks.
  for i in 0 ..< 240:
    discard h.idle()
    if h.ui.gui.nextWake().isNone and not h.ui.gui.frameWanted(): break

proc pumpClosed(h: var Harness) =
  ## drive frames (real time passing) until the closing dialog is gone
  for _ in 0 ..< 100:
    if not h.ui.gui.modalOpen(): break
    sleep(20)
    discard h.idle()
  doAssert not h.ui.gui.modalOpen(), "dialog exit never finished"

proc scrollTo(h: var Harness; key: string) =
  ## wheel the page (either direction) until the widget is in the viewport
  for _ in 0 ..< 32:
    let y = h.center(key).y
    if y >= 100 and y < 700: break
    let dir = if y < 100: 2'f32 else: -2'f32
    # Wheel over the page track so scrollable tables on the page keep
    # their own wheel input and elastic bounds.
    discard h.frame(WidgetInput(pointer: vec2(View.w - 24, 300), wheel: vec2(0, dir)))
    h.settle()

proc start(withGpu = false): Harness =
  galleryNowNs = 0
  result.g = initGallery()
  result.ui = newWidgetUi()
  result.ui.gui.runtime.clock.source = proc(): int64 = galleryNowNs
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
    h.scrollTo("counter/plus")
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
    # at 60fps the hover fade's next-frame wake lands here: still only
    # the hovered button is touched
    check still.len == 0 or still == toHashSet(["Button"])

  test "filtering, selecting and ordering keep every View in step":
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
    check "Table" notin ran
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
    check "Table" notin after
    check "Sidebar" notin ran
    check "OrderSummary" notin ran

  test "the wheel scrolls by moving boxes, not by re-running content":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/6")
    h.settle()
    discard h.idle()
    let View = h.ui.gui.widgetBounds(widgetId("scroll/page")).get
    let before = h.ui.gui.widgetBounds(widgetId("counter/plus")).get
    let inside = View.xy + vec2(View.w - 40, View.h / 2)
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

  test "wheeling away mid-overscroll-bounce follows without bouncing":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/6")
    h.settle()
    let View = h.ui.gui.widgetBounds(widgetId("scroll/page")).get
    let inside = View.xy + vec2(View.w - 40, View.h / 2)
    h.pointer = inside
    discard h.frame(WidgetInput(pointer: inside))
    h.settle()
    ## tug past the top, then wheel down again before the bounce
    ## settles: the new travel is follow, not another bounce
    discard h.frame(WidgetInput(pointer: inside, wheel: vec2(0, 3)))
    check h.ui.gui.runtime.scrollSpringOf(widgetId("scroll/page")).bouncing
    discard h.frame(WidgetInput(pointer: inside))
    discard h.frame(WidgetInput(pointer: inside, wheel: vec2(0, -3)))
    let spring = h.ui.gui.runtime.scrollSpringOf(widgetId("scroll/page"))
    check spring.target == 144'f32 and not spring.bouncing
    var peak = spring.shownOffset
    for _ in 1 .. 120:
      discard h.idle()
      peak = max(peak,
        h.ui.gui.runtime.scrollMetrics(widgetId("scroll/page")).offset)
    check peak - spring.target < 1'f32
    h.settle()
    check not h.ui.gui.runtime.scrollSpringOf(
      widgetId("scroll/page")).bouncing

  test "clipped controls ignore the pointer and visible ones respond":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/6")
    h.settle()
    let View = h.ui.gui.widgetBounds(widgetId("scroll/page")).get
    let bottom = View.y + View.h
    let first = h.ui.gui.widgetBounds(widgetId("scroll/star/0")).get
    let needed = first.y + first.h / 2 - bottom
    let inside = View.xy + vec2(20, 20)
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
    check lastBounds.y + lastBounds.h <= View.y + View.h + 1
    let starred = h.g.stars[last].value
    let ran = h.click("scroll/star/" & $last)
    h.settle()
    check h.g.stars[last].value != starred
    check "StarRow" in ran
    check "StarCount" in ran
    check "ScrollContent" notin ran
    check "Counter" notin ran

  test "the controls page scrolls at natural height instead of squashing":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/1")
    h.settle()
    check h.g.page.value == Controls
    let swatch0 = h.ui.gui.widgetBounds(widgetId("gallery/tip/swatch")).get
    check swatch0.y + swatch0.h > 720
    let inside = vec2(600, 300)
    h.pointer = inside
    discard h.frame(WidgetInput(pointer: inside))
    h.settle()
    for _ in 0 ..< 12:
      let tipNow = h.ui.gui.widgetBounds(widgetId("gallery/tip/save")).get
      if tipNow.y >= 0 and tipNow.y + tipNow.h <= 720: break
      discard h.frame(WidgetInput(pointer: inside, wheel: vec2(0, -10)))
      h.settle()
    let swatch1 = h.ui.gui.widgetBounds(widgetId("gallery/tip/swatch")).get
    check swatch1.y < swatch0.y
    check swatch1.y + swatch1.h <= 721
    let tip = h.ui.gui.widgetBounds(widgetId("gallery/tip/save")).get
    check tip.y >= 0 and tip.y + tip.h <= 720
    discard h.click("gallery/tip/save")
    h.settle()
    for _ in 0 ..< 12:
      if h.ui.gui.widgetBounds(widgetId("gallery/tip/swatch")).get.y ==
          swatch0.y: break
      discard h.frame(WidgetInput(pointer: inside, wheel: vec2(0, 10)))
      h.settle()
    check h.ui.gui.widgetBounds(widgetId("gallery/tip/swatch")).get.y ==
      swatch0.y

  test "switching tabs starts the page scroller at the top":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/6")   # Scrolling tab, fresh at top
    h.settle()
    let yTop = h.ui.gui.widgetBounds(widgetId("scroll/star/0")).get.y
    discard h.click("gallery/nav/1")   # Controls
    h.settle()
    discard h.frame(WidgetInput(pointer: vec2(600, 300), wheel: vec2(0, -2)))
    h.settle()                          # page scrolled down 96px
    discard h.click("gallery/nav/6")   # back to Scrolling
    h.settle()
    check h.ui.gui.widgetBounds(widgetId("scroll/star/0")).get.y == yTop

  test "dialogs are watched state":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/9")
    h.settle()
    discard h.click("team/alert")
    h.settle()
    check h.g.dialog.value == AlertDialog
    discard h.click("dialog/accept")
    h.settle()
    h.pumpClosed()
    check h.g.dialog.value == NoDialog
    check h.g.shownDialog == NoDialog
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
    h.pumpClosed()
    check h.g.dialog.value == NoDialog
    check h.g.shownDialog == NoDialog

  test "the dialogs tab shows the launchers and scrolls":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/9")
    h.settle()
    check h.g.page.value == DialogsPage
    for key in ["dialogs/external", "team/add", "team/alert", "team/confirm", "team/prompt",
                "team/copy", "dialogs/tail"]:
      doAssert h.ui.gui.widgetBounds(widgetId(key)).isSome, key
    let tail = h.ui.gui.widgetBounds(widgetId("dialogs/tail")).get
    check tail.y + tail.h > 720

  test "the dialogs checkbox switches the existing launchers to external windows":
    var h = start()
    h.g.page := DialogsPage
    h.g.overlayMonitors = @[OverlayMonitor(id: "DP-1", width: 1920, height: 1080)]
    h.g.overlayX = 90
    h.g.overlayY = 120
    h.settle()
    check not h.g.externalDialogs.value
    discard h.click("dialogs/external")
    h.settle()
    check h.g.externalDialogs.value
    for (launcher, button) in [("team/add", "dialog/cancel"), ("team/alert", "dialog/accept"),
                               ("team/confirm", "dialog/cancel"), ("team/prompt", "dialog/cancel")]:
      discard h.click(launcher)
      h.settle()
      let layers = h.ui.gui.runtime.layout.externalLayers
      require layers.len == 1
      check layers[0].key == widgetId("gallery/dialog")
      check layers[0].presentation.relative
      check layers[0].presentation.monitor == ""
      check layers[0].parentPosition + layers[0].panel.wh * 0.5'f32 == View.wh * 0.5'f32
      discard h.click(button)
      h.settle()
      h.pumpClosed()
    discard h.click("dialogs/external")
    h.settle()
    discard h.click("team/alert")
    h.settle()
    check h.ui.gui.modalOpen()
    check h.ui.gui.runtime.layout.externalLayers.len == 0

  test "wheel over an open dialog does not scroll the page behind it":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/9")
    h.settle()
    discard h.click("team/alert")
    h.settle()
    check h.g.dialog.value == AlertDialog
    let before = h.ui.gui.widgetBounds(widgetId("dialogs/tail")).get
    discard h.frame(WidgetInput(pointer: vec2(640, 360), wheel: vec2(0, -3)))
    h.settle()
    check h.ui.gui.widgetBounds(widgetId("dialogs/tail")).get.y == before.y
    discard h.click("dialog/accept")
    h.settle()
    h.pumpClosed()
    discard h.frame(WidgetInput(pointer: vec2(640, 360), wheel: vec2(0, -3)))
    h.settle()
    check h.ui.gui.widgetBounds(widgetId("dialogs/tail")).get.y < before.y

  test "decorated dialog minimizes to a restore pill and back":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/9")
    h.settle()
    discard h.click("team/decorated")
    h.settle()
    check h.g.dialog.value == DecoratedDialog
    check h.ui.gui.widgetBounds(widgetId("gallery/dialog/minimize")).isSome
    discard h.click("gallery/dialog/minimize")
    h.settle()
    check h.ui.gui.widgetBounds(widgetId("gallery/dialog/restore-pill")).isSome
    discard h.click("gallery/dialog/restore-pill")
    h.settle()
    check h.ui.gui.widgetBounds(widgetId("dialog/accept")).isSome
    discard h.click("gallery/dialog/fullscreen")
    h.settle()
    let fullPanel = h.ui.gui.layerPanel(widgetId("gallery/dialog")).get
    check abs(fullPanel.w - 1280'f32) < 1.0
    check abs(fullPanel.h - 720'f32) < 1.0
    discard h.click("gallery/dialog/fullscreen")
    h.settle()
    check h.ui.gui.layerPanel(widgetId("gallery/dialog")).get.w < 1280'f32
    let headerB = h.ui.gui.widgetBounds(widgetId("gallery/dialog/header")).get
    let hp = headerB.xy + vec2(30, headerB.h * 0.5'f32)
    h.pointer = hp
    discard h.frame(WidgetInput(pointer: hp, pressed: some(hp), held: true))
    for i in 0 ..< 4:
      discard h.frame(WidgetInput(pointer: hp + vec2(40, 0), held: true))
    discard h.frame(WidgetInput(pointer: hp + vec2(40, 0)))
    h.settle()
    check h.ui.dialogs[widgetId("gallery/dialog")].dx > 30
    discard h.click("dialog/cancel")
    h.settle()
    h.pumpClosed()
    check h.g.dialog.value == NoDialog

  test "gallery dock tab opens docked; undock and redock are user-driven":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/11")
    h.settle()
    let initial = h.ui.dockSnapshot("gallery-dock")
    check initial.seeded
    check not initial.panes["canvas"].float
    check initial.menuFor == ""
    check initial.active[DockZone.Center] == "canvas"
    discard h.click("gallery-dock/undock/canvas")
    h.settle()
    check h.ui.dockSnapshot("gallery-dock").panes["canvas"].float
    check h.g.activity.value[0].endsWith("Undocked pane into its own window: canvas")
    discard h.click("gallery-dock/docktab/canvas")
    h.settle()
    check h.ui.dockSnapshot("gallery-dock").menuFor == "canvas"
    discard h.click("gallery-dock/menurow/canvas/bottom")
    h.settle()
    var st = h.ui.dockSnapshot("gallery-dock")
    check not st.panes["canvas"].float
    check st.panes["canvas"].decl.zone == DockZone.Bottom
    check st.active[DockZone.Bottom] == "canvas"
    check h.g.activity.value[0].endsWith("Redocked canvas to DockZone.Bottom")
    discard h.click("gallery-dock/undock/canvas")
    h.settle()
    check h.ui.dockSnapshot("gallery-dock").panes["canvas"].float
    discard h.click("gallery-dock/docktab/canvas")
    h.settle()
    check h.ui.dockSnapshot("gallery-dock").menuFor == "canvas"
    discard h.click("gallery-dock/menurow/canvas/center")
    h.settle()
    st = h.ui.dockSnapshot("gallery-dock")
    check not st.panes["canvas"].float
    check st.panes["canvas"].decl.zone == DockZone.Center
  test "dock position menu docks flush below the docktab button":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/11")
    h.settle()
    discard h.click("gallery-dock/undock/explorer")
    h.settle()
    check h.ui.dockSnapshot("gallery-dock").panes["explorer"].float
    let btnB = h.ui.gui.widgetBounds(widgetId("gallery-dock/docktab/explorer")).get
    discard h.click("gallery-dock/docktab/explorer")
    h.settle()
    let panel = h.ui.gui.layerPanel(widgetId("gallery-dock/zonemenu/explorer"))
    check panel.isSome
    check abs(panel.get.x - btnB.x) < 1.0
    check abs(panel.get.y - (btnB.y + btnB.h + 4.0)) < 1.0
  test "popping out several panes does not crash":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/11")
    h.settle()
    discard h.click("gallery-dock/undock/canvas")
    h.settle()
    discard h.click("gallery-dock/undock/explorer")
    h.settle()
    discard h.click("gallery-dock/undock/inspector")
    h.settle()
    discard h.click("gallery-dock/undock/log")
    h.settle()
    let st = h.ui.dockSnapshot("gallery-dock")
    check st.panes["canvas"].float
    check st.panes["explorer"].float
    check st.panes["inspector"].float
    check st.panes["log"].float
    discard h.click("dockdemo/reset")
    h.settle()
    let restored = h.ui.dockSnapshot("gallery-dock")
    check not restored.panes["canvas"].float
    check not restored.panes["explorer"].float
    check not restored.panes["inspector"].float
    check not restored.panes["log"].float
  test "combo popover docks flush to the combo inside a dialog":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/9")
    h.settle()
    discard h.click("team/add")
    h.settle()
    check h.g.dialog.value == MemberDialog
    let comboB = h.ui.gui.widgetBounds(widgetId("form/role")).get
    discard h.click("form/role")
    h.settle()
    let panel = h.ui.gui.layerPanel(widgetId("form/role/pop"))
    check panel.isSome
    check abs(panel.get.x - comboB.x) < 1.0
    check abs(panel.get.y - (comboB.y + comboB.h + 4.0)) < 1.0
    check abs(panel.get.w - comboB.w) < 1.0
    let multiB = h.ui.gui.widgetBounds(widgetId("form/access")).get
    discard h.click("form/access")
    h.settle()
    let multiPanel = h.ui.gui.layerPanel(widgetId("form/access/pop"))
    check multiPanel.isSome
    check abs(multiPanel.get.x - multiB.x) < 1.0
    check abs(multiPanel.get.y - (multiB.y + multiB.h + 4.0)) < 1.0
    check abs(multiPanel.get.w - multiB.w) < 1.0
    discard h.click("dialog/cancel")
    h.settle()
    h.pumpClosed()
  test "combo popover docks flush to the combo inside an external dialog":
    var h = start()
    h.ui.externalOverlays.enabled = true
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/9")
    h.settle()
    discard h.click("dialogs/external")
    h.settle()
    check h.g.externalDialogs.value
    discard h.click("team/add")
    h.settle()
    check h.g.dialog.value == MemberDialog
    let dialogPanel = h.ui.gui.layerPanel(widgetId("gallery/dialog")).get
    let comboB = h.ui.gui.widgetBounds(widgetId("form/role")).get
    discard h.click("form/role")
    h.settle()
    var found = false
    for layer in h.ui.gui.runtime.layout.externalLayers:
      if layer.key == widgetId("form/role/pop"):
        found = true
        check layer.surface == widgetId("gallery/dialog")
        check abs(layer.parentPosition.x - (comboB.x - dialogPanel.x)) < 1.0
        check abs(layer.parentPosition.y - (comboB.y - dialogPanel.y + comboB.h + 4.0)) < 1.0
        check abs(layer.panel.w - comboB.w) < 1.0
    check found
    let multiB = h.ui.gui.widgetBounds(widgetId("form/access")).get
    discard h.click("form/access")
    h.settle()
    var foundMulti = false
    for layer in h.ui.gui.runtime.layout.externalLayers:
      if layer.key == widgetId("form/access/pop"):
        foundMulti = true
        check layer.surface == widgetId("gallery/dialog")
        check abs(layer.parentPosition.x - (multiB.x - dialogPanel.x)) < 1.0
        check abs(layer.parentPosition.y - (multiB.y - dialogPanel.y + multiB.h + 4.0)) < 1.0
        check abs(layer.panel.w - multiB.w) < 1.0
    check foundMulti
  test "the controls state combobox forces the whole section":
    var h = start()
    h.g.page := Controls
    discard h.idle()
    h.settle()
    check h.g.vsync.value
    discard h.click("controls/state")
    h.settle()
    discard h.click("controls/state/4")
    h.settle()
    check h.g.controlState.value == 4
    h.pointer = h.center("controls/vsync")
    discard h.idle()
    check h.ui.gui.runtime.cursorAt(h.pointer) == CursorKind.Default
    discard h.click("controls/vsync")
    check h.g.vsync.value
    discard h.click("controls/state")
    h.settle()
    discard h.click("controls/state/0")
    h.settle()
    check h.g.controlState.value == 0
    h.pointer = h.center("controls/vsync")
    discard h.idle()
    check h.ui.gui.runtime.cursorAt(h.pointer) == CursorKind.Pointer
    discard h.click("controls/vsync")
    check not h.g.vsync.value

  test "the controls tab shows every control":
    var h = start()
    h.g.page := Controls
    discard h.idle()
    h.settle()
    for key in ["controls/buttons/save", "controls/buttons/disabled",
                "controls/buttons/star", "controls/text", "controls/notes",
                "controls/number", "controls/tabs/0", "controls/menu/file",
                "controls/table/header0", "controls/tree/0",
                "controls/picker/square", "controls/scrolllist/scrollbar",
                "controls/volume/slider"]:
      doAssert h.ui.gui.widgetBounds(widgetId(key)).isSome, key
    discard h.click("controls/buttons/save")
    h.settle()
    check h.g.activity.value[0].endsWith("Button: Save")
    h.scrollTo("controls/menu/file")
    discard h.click("controls/menu/file")
    h.settle()
    discard h.click("controls/menu/file/0")
    h.settle()
    check h.g.activity.value[0].endsWith("Menu: New")

  test "the cards tab shows panel and card variants":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/8")
    h.settle()
    check h.g.page.value == Cards
    for key in ["cards/shadow-outline", "cards/outline", "cards/fill-only",
                "cards/outline-only", "cards/plain", "cards/accent",
                "cards/r0", "cards/r6", "cards/r12", "cards/r20",
                "cards/card-action", "cards/slider"]:
      doAssert h.ui.gui.widgetBounds(widgetId(key)).isSome, key
    discard h.click("cards/card-action")
    h.settle()
    check h.g.activity.value[0].endsWith("Card action pressed")

  test "the tables tab sorts, selects, filters and renders edge cases":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("gallery/nav/10")
    h.settle()
    check h.g.page.value == TablesPage
    for key in ["tables/main/header0", "tables/main/header1",
                "tables/main/header2", "tables/main/filter",
                "tables/main/scrollbar", "tables/visible", "tables/filter",
                "tables/filtered/row0", "tables/numeric/header1",
                "tables/numeric/row3", "tables/empty/header0",
                "tables/ragged/row0", "tables/wide/header0",
                "tables/wide/scrollbar-x"]:
      doAssert h.ui.gui.widgetBounds(widgetId(key)).isSome, key
    check h.ui.gui.widgetBounds(widgetId("tables/empty/row0")).isNone
    # preset before first currentUi().gui.build: Units descending (column 2)
    check h.g.tablesSort.value.active
    check h.g.tablesSort.value.column == 2
    check h.g.tablesSort.value.descending
    # clicking the active header flips the direction
    discard h.click("tables/main/header2")
    h.settle()
    check h.g.tablesSort.value.column == 2
    check not h.g.tablesSort.value.descending
    # the Category header is a combobox that filters the column
    discard h.click("tables/main/filter")
    h.settle()
    check h.ui.gui.widgetBounds(widgetId("tables/main/filter/2")).isSome
    discard h.click("tables/main/filter/2")
    h.settle()
    check h.g.tablesCategory.value == 2
    # back to original order, then select: Picked fires once, not twice
    discard h.click("tables/clear-sort")
    h.settle()
    check not h.g.tablesSort.value.active
    discard h.click("tables/main/row0")
    h.settle()
    check h.g.tablesRow.value == h.g.visibleItems("", 2)[0]
    check "Labels 2" in h.g.tablesPicked.value
    check "Office" in h.g.tablesPicked.value
    let notes = h.g.activity.value.len
    discard h.click("tables/main/row0")
    h.settle()
    check h.g.activity.value.len == notes
    # numeric sorting: 2 < 9 < 10 < 100, not lexicographic
    h.scrollTo("tables/numeric/header1")
    discard h.click("tables/numeric/header1")
    h.settle()
    check h.g.numericSort.value.active
    check h.g.numericSort.value.column == 1
    check not h.g.numericSort.value.descending
    # row ids are grid (display) indices: 2 first, then the 9s, 100 last -
    # picking the first row proves the display order, not just positions
    discard h.click("tables/numeric/row0")
    h.settle()
    check h.g.activity.value[0].endsWith("Numeric table row: Alan Turing")
    let two = h.ui.gui.widgetBounds(widgetId("tables/numeric/row0")).get
    let nine = h.ui.gui.widgetBounds(widgetId("tables/numeric/row1")).get
    let hundred = h.ui.gui.widgetBounds(widgetId("tables/numeric/row5")).get
    check two.y < nine.y and nine.y < hundred.y
    h.scrollTo("tables/numeric/row5")
    discard h.click("tables/numeric/row5")
    h.settle()
    check h.g.activity.value[0].endsWith("Numeric table row: Grace Hopper")
    # the filtering demo hands the table only the matching rows
    h.scrollTo("tables/filter")
    discard h.click("tables/filter")
    discard h.typeText("tape")
    h.settle()
    check h.g.tablesFilterText.value == "tape"
    check h.ui.gui.widgetBounds(widgetId("tables/filtered/row0")).isSome
    discard h.typeText("zzzz")
    h.settle()
    check h.g.visibleItems(h.g.tablesFilterText.value, 0).len == 0
    check h.ui.gui.widgetBounds(widgetId("tables/filtered/row0")).isNone
    # dragging a header's right edge resizes the column
    h.scrollTo("tables/wide/header0")
    let cell = h.ui.gui.widgetBounds(widgetId("tables/wide/header0")).get
    let grab = vec2(cell.x + cell.w - 4, cell.y + cell.h / 2)
    h.pointer = grab
    discard h.frame(WidgetInput(pointer: grab, pressed: some(grab), held: true))
    for step in 1 .. 4:
      let point = grab + vec2(step.float32 * 15, 0)
      discard h.frame(WidgetInput(pointer: point, held: true))
    discard h.frame(WidgetInput(pointer: grab + vec2(60, 0)))
    h.settle()
    check h.g.wideWidths.value[0] > 230'f32
    # a sideways wheel slides the wide table through its viewport:
    # positive x scrolls right, pixel-smooth (no column snap)
    let wideHead = h.center("tables/wide/header0")
    h.pointer = wideHead
    discard h.frame(WidgetInput(pointer: wideHead, wheel: vec2(3, 0)))
    h.settle()
    check h.g.wideScrollX.offset == 144'f32
    discard h.frame(WidgetInput(pointer: wideHead, wheel: vec2(-3, 0)))
    h.settle()
    check h.g.wideScrollX.offset == 0'f32

  test "the color picker paints on the color tab":
    doAssert initEllipseVideo(offscreen = true), $getError()
    defer: sdl3.quit()
    var h = start()
    h.artist = createArtist2D(nil, vec2(1280, 720))
    defer: h.artist.close()
    h.canvas = h.artist.createCanvas(1280, 720)
    h.ui.font = h.artist.loadWidgetFontData(
      readFile(currentSourcePath.parentDir / ".." / ".." / ".." /
        "assets/fonts/inter/Inter-Regular.ttf"),
      [readFile(currentSourcePath.parentDir / ".." / ".." / ".." /
        "assets/fonts/dejavu/DejaVuSans-Symbols.ttf")], icons = [readFile(currentSourcePath.parentDir / ".." / ".." / ".." / "assets/fonts/lucide/lucide.ttf")])
    h.ui.gui.debug = false
    h.g.page := ColorPage
    h.ui.gui.damageAll()
    discard h.idle()
    h.settle()
    h.ui.gui.damageAll()
    discard h.idle()
    let square = h.ui.gui.widgetBounds(
      widgetId("color/picker/square")).get
    let pixels = h.artist.readPixels(h.canvas)
    var colorsFound = 0
    var seen: seq[ColorRGBX]
    for y in int(square.y) ..< int(square.y + square.h):
      for x in int(square.x) ..< int(square.x + square.w):
        let c = pixels[y * 1280 + x]
        var found = false
        for s in seen:
          if s == c:
            found = true
            break
        if not found:
          seen.add c
          inc colorsFound
    check colorsFound > 100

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
  doAssert initEllipseVideo(offscreen = true), $getError()
  defer: sdl3.quit()
  var h = start()
  h.artist = createArtist2D(nil, vec2(1280, 720))
  defer: h.artist.close()
  h.canvas = h.artist.createCanvas(1280, 720)
  h.ui.font = h.artist.loadWidgetFontData(
    readFile(currentSourcePath.parentDir / ".." / ".." / ".." / "assets/fonts/inter/Inter-Regular.ttf"),
    [readFile(currentSourcePath.parentDir / ".." / ".." / ".." / "assets/fonts/dejavu/DejaVuSans-Symbols.ttf")], icons = [readFile(currentSourcePath.parentDir / ".." / ".." / ".." / "assets/fonts/lucide/lucide.ttf")])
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
  h.settle()
  h.shoot(directory / "team.rgba")
  discard h.click("gallery/nav/9")
  discard h.click("team/add")
  h.settle()
  h.shoot(directory / "dialogs.rgba")
  discard h.click("dialog/cancel")
  h.pumpClosed()
  discard h.click("gallery/nav/2")
  h.settle()
  h.shoot(directory / "text.rgba")
  discard h.click("gallery/nav/10")
  h.settle()
  h.shoot(directory / "tables.rgba")
  h.pointer = vec2(600, 300)
  for _ in 0 ..< 6:
    discard h.frame(WidgetInput(pointer: vec2(600, 300), wheel: vec2(0, -2)))
    h.settle()
  h.shoot(directory / "tables2.rgba")
  h.g.wideScrollX.offset = 300
  h.g.wideRow := 0   # dirty the demo so it rebuilds at the new offset
  h.settle()
  h.shoot(directory / "tables3.rgba")
  h.g.wideScrollX.offset = 110
  h.g.wideRow := 1
  h.settle()
  h.shoot(directory / "tables5.rgba")
  h.g.wideScrollX.offset = 0
  h.g.wideRow := -1
  h.settle()
  for _ in 0 ..< 12:
    discard h.frame(WidgetInput(pointer: vec2(600, 300), wheel: vec2(0, -2)))
    h.settle()
  h.shoot(directory / "tables4.rgba")
  discard h.click("gallery/nav/6")
  h.settle()
  let View = h.ui.gui.widgetBounds(widgetId("scroll/page")).get
  let inside = View.xy + vec2(View.w - 40, 40)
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
  discard h.click("gallery/nav/11")
  h.settle()
  h.shoot(directory / "dock.rgba")
  echo "screenshots written to ", directory

let index = commandLineParams().find("--shots")
if index >= 0:
  screenshots(commandLineParams()[index + 1])
