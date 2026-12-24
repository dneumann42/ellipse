import std/[options, os, sequtils, sets, tables, unittest]
import sdl3
import ellipse/ui/widgets
import ellipse/overlays/native
import ellipse/platform/video

var view = rect(0, 0, 1280, 720)

type Harness = object
  ui: WidgetUi
  pointer: Vec2
  artist: Artist2D
  canvas: Canvas

var nowNs: int64
var dockComboSel = 0

proc bodyWidget(ui: var WidgetUi; id: string; label: string): WidgetNode =
  let wid = widgetId(id)
  currentUi().gui.build:
    box(wid, id = wid, width = 200'px, height = 80'px):
      fill(theme.field, 6)
      textPaint(label, 15, theme.text)

proc frame(h: var Harness; input: WidgetInput): HashSet[string] =
  nowNs += 16_666_667
  h.ui.gui.runtime.flashes.setLen(0)
  h.ui.beginWidgets(view, view, input)
  let tree = h.ui.build:
    column(gap = 0'px, grow = 1):
      Dock("main", gap = 8'px, radius = 12'f32):
        left "explorer", "Explorer", 280'px:
          bodyWidget(currentUi(),  "dock-body/explorer", "Explorer body")
        right "inspector", "Inspector", 300'px, radius = 0:
          bodyWidget(currentUi(),  "dock-body/inspector", "Inspector body")
        bottom "log", "Log", 170'px:
          bodyWidget(currentUi(),  "dock-body/log", "Log body")
        center "canvas", "Canvas":
          ComboBox(widgetId("dock-combo"), "dock-combo", ["Alpha", "Beta"], dockComboSel)
        center "preview", "Preview":
          bodyWidget(currentUi(),  "dock-body/preview", "Preview body")
  if h.artist != nil:
    h.artist.beginFrame()
    discard h.ui.gui.renderDamage(h.artist, h.canvas, tree, some(h.ui.theme.background))
    h.artist.endFrame()
  else:
    h.ui.gui.resolveOnly(tree)
  for flash in h.ui.gui.runtime.flashes:
    if flash.reason != Descendant: result.incl flash.name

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

proc settle(h: var Harness) =
  for i in 0 ..< 240:
    discard h.idle()
    if h.ui.gui.nextWake().isNone and not h.ui.gui.frameWanted(): break

proc start(): Harness =
  nowNs = 0
  result.ui = newWidgetUi()
  result.ui.theme = darkWidgets()
  result.ui.gui.runtime.clock.source = proc(): int64 = nowNs
  result.ui.gui.debug = true
  result.ui.externalOverlays.enabled = true
  result.ui.externalOverlays.monitors = overlayMonitors()
  result.pointer = vec2(-1, -1)

proc dragTo(h: var Harness; fromKey: string; toPoint: Vec2) =
  ## press a tab, travel in held steps, release at the target point
  let start = h.center(fromKey)
  h.pointer = start
  discard h.frame(WidgetInput(pointer: start, pressed: some(start), held: true))
  for i in 1 .. 8:
    let p = start + (toPoint - start) * (i.float32 / 8'f32)
    h.pointer = p
    discard h.frame(WidgetInput(pointer: p, held: true))
  discard h.frame(WidgetInput(pointer: toPoint))

suite "dock":
  test "zones lay out left center right bottom with declared sizes":
    var h = start()
    discard h.idle()
    h.settle()
    let explorer = h.ui.gui.widgetBounds(widgetId("dock-body/explorer")).get
    let canvas = h.ui.gui.widgetBounds(widgetId("dock-combo")).get
    let inspector = h.ui.gui.widgetBounds(widgetId("dock-body/inspector")).get
    let log = h.ui.gui.widgetBounds(widgetId("dock-body/log")).get
    check explorer.x < canvas.x
    check canvas.x < inspector.x
    check log.y > canvas.y
    let st = h.ui.dockSnapshot("main")
    check st.leftW == 280'f32
    check st.rightW == 300'f32
    check st.bottomH == 170'f32
    check st.active[DockZone.Center] == "canvas"
    check h.ui.gui.widgetBounds(widgetId("main/split/left")).isSome
    check h.ui.gui.widgetBounds(widgetId("main/split/bottom")).isSome
    ## balanced gaps: splitters carry the full gap on both axes
    check h.ui.gui.widgetBounds(
      widgetId("main/split/left")).get.w == 8'f32
    check h.ui.gui.widgetBounds(
      widgetId("main/split/bottom")).get.h == 8'f32

  test "dragging a splitter resizes the zone":
    var h = start()
    discard h.idle()
    h.settle()
    let split = h.ui.gui.widgetBounds(widgetId("main/split/left")).get
    let c = split.xy + split.wh * 0.5'f32
    h.pointer = c
    discard h.frame(WidgetInput(pointer: c, pressed: some(c), held: true))
    for i in 0 ..< 6:
      discard h.frame(WidgetInput(pointer: c + vec2(60, 0), held: true))
    discard h.frame(WidgetInput(pointer: c + vec2(60, 0)))
    h.settle()
    check h.ui.dockSnapshot("main").leftW > 335'f32

  test "splitter and tab hover leave pane bodies cached":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.ui.gui.runtime.takeDamage(view)
    h.pointer = h.center("main/split/left")
    let splitter = h.idle()
    check "main/split/left" in splitter
    check h.ui.gui.runtime.currentCursor() == CursorKind.EwResize
    let damage = h.ui.gui.runtime.takeDamage(view)
    check not damage.full and damage.rects.len > 0
    check damage.rects.allIt(it.w < 24)
    h.pointer = h.center("main/tab/preview")
    let tab = h.idle()
    check "main/tab/preview/title" in tab
    check "main/tab/preview/decoration" in tab
    for id in ["main/panel/explorer", "main/panel/canvas", "main/panel/inspector",
               "main/panel/log"]:
      check id notin splitter and id notin tab

  test "panel wheel and tab activation keep the rest of a cached workspace intact":
    var h = start()
    var toolbarRuns, sideRuns, previewRuns: int
    let scroller = widgetId("split-workspace/scroll")
    proc sideBody(): WidgetNode =
      inc sideRuns
      bodyWidget(h.ui, "split-workspace/side", "Side")
    proc previewBody(): WidgetNode =
      inc previewRuns
      bodyWidget(h.ui, "split-workspace/preview", "Preview")
    proc step(input: WidgetInput) =
      nowNs += 16_666_667
      h.ui.beginWidgets(view, view, input)
      let tree = h.ui.build:
        region(widgetId("split-workspace")):
          let toolbar = region(widgetId("split-workspace/toolbar")):
            inc toolbarRuns
            bodyWidget(h.ui, "split-workspace/tools", "Toolbar")
          let dock = Dock("isolation"):
            left "side", "Side", 160'px:
              sideBody()
            center "content", "Content":
              region(scroller):
                var rows: seq[WidgetNode]
                for index in 0 ..< 20:
                  rows.add bodyWidget(h.ui, "split-workspace/row/" & $index, "Row")
                    .withSizing(shrink = 0)
                column(rows, overflowY = OverflowMode.Auto)
                  .withSizing(grow = 1, limits = SizeLimits(min: px(0)))
            center "preview", "Preview":
              previewBody()
          column([toolbar, dock], gap = 8'px).withSizing(grow = 1)
      h.ui.gui.resolveOnly(tree)
    let outside = WidgetInput(pointer: vec2(-1, -1))
    step(outside)
    step(outside)
    let side = h.ui.gui.widgetBounds(widgetId("isolation/panel/side")).get
    let tools = h.ui.gui.widgetBounds(widgetId("split-workspace/tools")).get
    discard h.ui.gui.runtime.takeDamage(view)
    let blank = WidgetInput(pointer: side.xy + side.wh * 0.5'f32, wheel: vec2(0, -1))
    h.ui.routeInput(blank)
    check not h.ui.gui.frameWanted()
    let point = h.center("split-workspace/row/0")
    let scroll = WidgetInput(pointer: point, wheel: vec2(0, -2))
    h.ui.routeInput(scroll)
    step(scroll)
    check h.ui.gui.runtime.scrollTargetOf(scroller) > 0
    var repainted = false
    for _ in 0 ..< 50:
      step(WidgetInput(pointer: point))
      let damage = h.ui.gui.runtime.takeDamage(view)
      check not damage.full
      check damage.rects.allIt(not it.intersects(side) and not it.intersects(tools))
      repainted = repainted or damage.rects.len > 0
    check h.ui.gui.runtime.scrollMetrics(scroller).offset > 0
    check repainted
    let tab = h.center("isolation/tab/preview")
    step(WidgetInput(pointer: tab, pressed: some(tab), held: true))
    check h.ui.dockSnapshot("isolation").active[DockZone.Center] == "preview"
    for _ in 0 ..< 50:
      let damage = h.ui.gui.runtime.takeDamage(view)
      check not damage.full
      check damage.rects.allIt(not it.intersects(side) and not it.intersects(tools))
      step(WidgetInput(pointer: tab))
    check toolbarRuns == 1 and sideRuns == 1 and previewRuns == 1

  test "center tabs switch the active pane":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("main/tab/preview")
    h.settle()
    check h.ui.dockSnapshot("main").active[DockZone.Center] == "preview"
    check h.ui.gui.widgetBounds(widgetId("dock-body/preview")).isSome
    check h.ui.gui.widgetBounds(widgetId("dock-combo")).isNone

  test "undock floats the pane as a windowed external layer, redock-as-tab returns it":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("main/undock/canvas")
    h.settle()
    var st = h.ui.dockSnapshot("main")
    check st.panes["canvas"].float
    var found = false
    for layer in h.ui.gui.runtime.layout.externalLayers:
      if layer.key == widgetId("main/float/canvas"):
        found = true
        check layer.presentation.external
        check layer.presentation.windowed
    check found
    discard h.click("main/docktab/canvas")
    h.settle()
    check h.ui.dockSnapshot("main").menuFor == "canvas"
    discard h.click("main/menurow/canvas/right")
    h.settle()
    st = h.ui.dockSnapshot("main")
    check not st.panes["canvas"].float
    check st.panes["canvas"].decl.zone == DockZone.Right
    check st.active[DockZone.Right] == "canvas"
    check "inspector" in st.order[DockZone.Right]

  test "undock pops out at the pane's UI size and position, resizable":
    var h = start()
    discard h.idle()
    h.settle()
    let panelBefore = h.ui.gui.widgetBounds(widgetId("main/panel/canvas")).get
    discard h.click("main/undock/canvas")
    h.settle()
    let popped = h.ui.dockSnapshot("main").panes["canvas"]
    check popped.float
    check popped.floatAnchored
    check popped.floatX == panelBefore.x
    check popped.floatY == panelBefore.y
    let panel = h.ui.gui.layerPanel(widgetId("main/float/canvas")).get
    check abs(panel.w - panelBefore.w) < 1.0
    check abs(panel.h - panelBefore.h) < 1.0
    var found = false
    for layer in h.ui.gui.runtime.layout.externalLayers:
      if layer.key == widgetId("main/float/canvas"):
        found = true
        check layer.presentation.windowed
        check layer.presentation.resizable
        check layer.presentation.anchored
        check layer.presentation.x == int32(panelBefore.x)
        check layer.presentation.y == int32(panelBefore.y)
        check abs(layer.parentPosition.x - panelBefore.x) < 1.0
        check abs(layer.parentPosition.y - panelBefore.y) < 1.0
    check found

  test "reported native resize is adopted as the floating pane size":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("main/undock/canvas")
    h.settle()
    check h.ui.dockSnapshot("main").panes["canvas"].float
    ## simulate the helper reporting a user drag-resize to 640x480 logical
    h.ui.externalOverlays.entries[widgetId("main/float/canvas")] =
      ExternalOverlayEntry(status: OverlayStatus(
        placement: OverlayPlacement.CompositorPlaced, width: 640, height: 480))
    discard h.idle()
    h.settle()
    let p = h.ui.dockSnapshot("main").panes["canvas"]
    check abs(p.floatW - 628'f32) < 1.0
    check abs(p.floatH - 468'f32) < 1.0
    let panel = h.ui.gui.layerPanel(widgetId("main/float/canvas")).get
    check abs(panel.w - 640'f32) < 1.0
    check abs(panel.h - 480'f32) < 1.0

  test "in-app undock lands on the pane rect and the corner grip resizes it":
    var h = start()
    h.ui.externalOverlays.enabled = false
    discard h.idle()
    h.settle()
    let before = h.ui.gui.widgetBounds(widgetId("main/panel/explorer")).get
    discard h.click("main/undock/explorer")
    h.settle()
    check h.ui.dockSnapshot("main").panes["explorer"].float
    let panel = h.ui.gui.layerPanel(widgetId("main/float/explorer")).get
    check abs(panel.x - before.x) < 1.0
    check abs(panel.y - before.y) < 1.0
    check abs(panel.w - before.w) < 1.0
    check abs(panel.h - before.h) < 1.0
    let grip = h.ui.gui.widgetBounds(widgetId("main/floatgrip/explorer")).get
    let c = grip.xy + grip.wh * 0.5'f32
    h.pointer = c
    discard h.frame(WidgetInput(pointer: c, pressed: some(c), held: true))
    for i in 0 ..< 4:
      discard h.frame(WidgetInput(pointer: c + vec2(60, 40), held: true))
    discard h.frame(WidgetInput(pointer: c + vec2(60, 40)))
    h.settle()
    let p = h.ui.dockSnapshot("main").panes["explorer"]
    check p.floatW > before.w - 12'f32 + 50'f32
    check p.floatH > before.h - 12'f32 + 30'f32
    let grown = h.ui.gui.layerPanel(widgetId("main/float/explorer")).get
    check abs(grown.w - (before.w + 60'f32)) < 2.0
    check abs(grown.h - (before.h + 40'f32)) < 2.0

  test "redock-replace closes the displaced pane":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("main/undock/canvas")
    h.settle()
    discard h.click("main/docktab/canvas")
    h.settle()
    check h.ui.dockSnapshot("main").menuFor == "canvas"
    discard h.click("main/menurow-replace/canvas/right")
    h.settle()
    let st = h.ui.dockSnapshot("main")
    check "inspector" in st.closed
    check st.active[DockZone.Right] == "canvas"
    check not st.panes["canvas"].float

  test "close removes a pane and resetDock restores declarations":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("main/close/log")
    h.settle()
    check "log" in h.ui.dockSnapshot("main").closed
    check h.ui.gui.widgetBounds(widgetId("dock-body/log")).isNone
    h.ui.resetDock("main")
    h.settle()
    check h.ui.dockSnapshot("main").closed.len == 0
    check h.ui.gui.widgetBounds(widgetId("dock-body/log")).isSome

  test "window decoration buttons fire their actions":
    var h = start()
    var minHit, fsHit, closeHit = false
    proc decoFrame(h: var Harness; input: WidgetInput) =
      nowNs += 16_666_667
      h.ui.gui.runtime.flashes.setLen(0)
      h.ui.beginWidgets(view, view, input)
      let tree = h.ui.build:
        column(gap = 0'px):
          WindowDecoration(h.ui, "deco", "Decorated",
            WindowActions(
              onMinimize: proc() {.closure.} = minHit = true,
              onFullscreen: proc() {.closure.} = fsHit = true,
              onClose: proc() {.closure.} = closeHit = true))
      h.ui.gui.resolveOnly(tree)
    for i in 0 ..< 3:
      decoFrame(h, WidgetInput(pointer: vec2(-1, -1)))
    proc pressAt(h: var Harness; key: string) =
      let point = h.center(key)
      h.pointer = point
      decoFrame(h, WidgetInput(pointer: point, pressed: some(point), held: true))
      decoFrame(h, WidgetInput(pointer: point))
    pressAt(h, "deco/minimize")
    check minHit
    pressAt(h, "deco/fullscreen")
    check fsHit
    pressAt(h, "deco/close")
    check closeHit

  test "combo popover docks flush inside an undocked pane":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("main/undock/canvas")
    h.settle()
    check h.ui.dockSnapshot("main").panes["canvas"].float
    let floatPanel = h.ui.gui.layerPanel(widgetId("main/float/canvas")).get
    let comboB = h.ui.gui.widgetBounds(widgetId("dock-combo")).get
    discard h.click("dock-combo")
    h.settle()
    var found = false
    for layer in h.ui.gui.runtime.layout.externalLayers:
      if layer.key == widgetId("dock-combo/pop"):
        found = true
        check layer.surface == widgetId("main/float/canvas")
        check abs(layer.parentPosition.x - (comboB.x - floatPanel.x)) < 1.0
        check abs(layer.parentPosition.y -
          (comboB.y - floatPanel.y + comboB.h + 4.0)) < 1.0
        check abs(layer.panel.w - comboB.w) < 1.0
    check found
  test "undocked pane fullscreen uses the work area of the monitor it moved to":
    var h = start()
    let original = OverlayMonitor(id: "original", width: 1920, height: 1080, scale: 1)
    let destination = OverlayMonitor(id: "destination", x: 1920, width: 1600,
      height: 1200, scale: 1.25, units: OverlayMonitorUnits.PhysicalPixels)
    h.ui.externalOverlays.monitors = @[original, destination]
    h.ui.externalOverlays.workAreas[destination.id] = (0'i32, 25'i32, 1600'i32, 1175'i32)
    discard h.idle()
    h.settle()
    discard h.click("main/undock/canvas")
    h.settle()
    let pane = widgetId("main/float/canvas")
    let normalSize = h.ui.gui.layerPanel(pane).get.wh
    h.ui.externalOverlays.entries[pane] = ExternalOverlayEntry(monitor: original,
      status: OverlayStatus(placement: OverlayPlacement.Positioned, monitor: destination.id))
    discard h.click("main/float/canvas/fullscreen")
    h.settle()
    check h.ui.dockSnapshot("main").panes["canvas"].full
    check h.ui.gui.layerPanel(pane).get.wh == vec2(1280, 940)
    discard h.click("main/float/canvas/fullscreen")
    h.settle()
    check not h.ui.dockSnapshot("main").panes["canvas"].full
    check h.ui.gui.layerPanel(pane).get.wh == normalSize
  test "dragging a docked pane bar pops it out":
    var h = start()
    discard h.idle()
    h.settle()
    let spacer = h.ui.gui.widgetBounds(widgetId("main/pane/explorer")).get
    let c = spacer.xy + spacer.wh * 0.5'f32
    h.pointer = c
    discard h.frame(WidgetInput(pointer: c, pressed: some(c), held: true))
    for i in 0 ..< 4:
      discard h.frame(WidgetInput(pointer: c + vec2(24, 0), held: true))
    discard h.frame(WidgetInput(pointer: c + vec2(24, 0)))
    h.settle()
    check h.ui.dockSnapshot("main").panes["explorer"].float

  test "undocked pane toolbar drags the floating pane in-app":
    var h = start()
    h.ui.externalOverlays.enabled = false
    discard h.idle()
    h.settle()
    discard h.click("main/undock/canvas")
    h.settle()
    check h.ui.dockSnapshot("main").panes["canvas"].float
    let headerB = h.ui.gui.widgetBounds(widgetId("main/float/canvas/header")).get
    let startDx = h.ui.dialogs[widgetId("main/float/canvas")].dx
    let c = headerB.xy + vec2(30, headerB.h * 0.5'f32)
    h.pointer = c
    discard h.frame(WidgetInput(pointer: c, pressed: some(c), held: true))
    for i in 0 ..< 4:
      discard h.frame(WidgetInput(pointer: c + vec2(40, 0), held: true))
    discard h.frame(WidgetInput(pointer: c + vec2(40, 0)))
    h.settle()
    ## dx started at the pane's old center offset (not 0), so assert the
    ## drag delta rather than an absolute value
    check h.ui.dialogs[widgetId("main/float/canvas")].dx > startDx + 30
  test "dock tabs animate after a long idle and settle without input":
    doAssert initEllipseVideo(offscreen = true), $getError()
    defer: sdl3.quit()
    var h = start()
    h.artist = createArtist2D(nil, vec2(1280, 720))
    defer: h.artist.close()
    h.canvas = h.artist.createCanvas(1280, 720)
    h.ui.gui.debug = false
    h.ui.gui.setAnimationSpeed(1)
    discard h.idle()
    h.settle()

    let tab = h.ui.gui.widgetBounds(widgetId("main/tab/preview")).get
    let point = tab.xy + tab.wh * 0.5'f32
    let at = int(tab.y + 2) * 1280 + int(point.x)
    let recessed = h.artist.readPixels(h.canvas)[at]
    nowNs += 5_000_000_000'i64
    discard h.frame(WidgetInput(pointer: point, pressed: some(point), held: true))
    check h.ui.dockSnapshot("main").active[DockZone.Center] == "preview"
    check h.artist.readPixels(h.canvas)[at] == recessed
    check h.ui.gui.nextWake().isSome

    discard h.frame(WidgetInput(pointer: point, pointerReleased: some(point)))
    h.settle()
    check h.artist.readPixels(h.canvas)[at] != recessed
    check h.ui.gui.nextWake().isNone

  test "rounded pane corners are cut, square pane corners are filled":
    doAssert initEllipseVideo(offscreen = true), $getError()
    defer: sdl3.quit()
    var h = start()
    h.artist = createArtist2D(nil, vec2(1280, 720))
    defer: h.artist.close()
    h.canvas = h.artist.createCanvas(1280, 720)
    h.ui.font = h.artist.loadWidgetFontData(
      readFile(currentSourcePath.parentDir / ".." /
        "assets/fonts/inter/Inter-Regular.ttf"),
      [readFile(currentSourcePath.parentDir / ".." /
        "assets/fonts/dejavu/DejaVuSans-Symbols.ttf")], icons = [readFile(currentSourcePath.parentDir / ".." / "assets/fonts/lucide/lucide.ttf")])
    h.ui.gui.debug = false
    discard h.idle()
    let pixels = h.artist.readPixels(h.canvas)
    proc pixelAt(x, y: float32): ColorRGBX =
      pixels[int(y) * 1280 + int(x)]
    proc far(c: ColorRGBX; ink: chroma.Color): bool =
      let d = proc(v: float32; b: uint8): float32 =
        abs(v * 255'f32 - b.float32)
      d(ink.r, c.r) > 14 or d(ink.g, c.g) > 14 or d(ink.b, c.b) > 14
    let rounded = h.ui.gui.widgetBounds(widgetId("main/panel/explorer")).get
    let square = h.ui.gui.widgetBounds(widgetId("main/panel/inspector")).get
    ## folder tabs sit above the panel body (fill starts 24px into the
    ## panel bounds): the rounded body corner is cut just below the
    ## tab row, the square (radius 0) pane's corner is filled
    ## panel bounds are the content box (tab bar above); top-left is
    ## squared by the folder-tab junction, top-right keeps the cut
    check pixelAt(rounded.x + rounded.w - 1, rounded.y) ==
      pixelAt(rounded.x + rounded.w + 3, rounded.y + 50)
    check not far(pixelAt(square.x + 1, square.y + 30), h.ui.theme.panel)
    ## active tab outline ends at the panel top edge: no border stub
    ## hanging below it inside the panel (tab right edge, 3px under the
    ## junction, is plain panel fill)
    let expTab = h.ui.gui.widgetBounds(widgetId("main/tab/explorer")).get
    check not far(pixelAt(expTab.x + expTab.w - 1, expTab.y + 27),
      h.ui.theme.panel)
    ## left border runs straight up into the flush first tab: at the
    ## old arc's cut zone the pixel is border line, not background
    let leftEdge = pixelAt(rounded.x, rounded.y + 30)
    check far(leftEdge, h.ui.theme.background)
    check not far(leftEdge, h.ui.theme.border)
    ## bridged over the tab fill: border line continues through the
    ## junction zone instead of breaking under the fill
    check not far(pixelAt(rounded.x, rounded.y + 2), h.ui.theme.border)
    ## the corner straightening must not erase the rest of the border:
    ## top edge far from the corner and left edge near the bottom
    check not far(pixelAt(rounded.x + rounded.w - 20, rounded.y - 2),
      h.ui.theme.border)
    check not far(pixelAt(rounded.x, rounded.y + rounded.h - 20),
      h.ui.theme.border)

    # On the initial frame the body fill reaches the bottom outline
    # without another horizontal stroke inside the panel.
    let bottom = rounded.y + rounded.h
    let body = h.ui.gui.widgetBounds(widgetId("dock-body/explorer")).get
    let interior = pixelAt(rounded.x + 20, bottom - 2)
    check not far(interior, h.ui.theme.panel)
    require int(body.y + body.h) < int(bottom - 2)
    for y in int(body.y + body.h) .. int(bottom - 2):
      check pixelAt(rounded.x + 20, y.float32) == interior

  test "small window clamps zones effectively without mutating stored sizes":
    var h = start()
    discard h.idle()
    h.settle()
    check h.ui.dockSnapshot("main").leftW == 280'f32
    view = rect(0, 0, 640, 480)
    defer: view = rect(0, 0, 1280, 720)
    discard h.idle()
    h.settle()
    discard h.idle()
    h.settle()
    let splitL = h.ui.gui.widgetBounds(widgetId("main/split/left")).get
    let splitR = h.ui.gui.widgetBounds(widgetId("main/split/right")).get
    let centerW = splitR.x - (splitL.x + splitL.w)
    check centerW > 140'f32
    let inspector = h.ui.gui.widgetBounds(widgetId("dock-body/inspector")).get
    check inspector.x + inspector.w <= 641'f32
    check splitR.x < 640'f32
    check h.ui.dockSnapshot("main").leftW == 280'f32 ## stored size unmutated
    check h.ui.dockSnapshot("main").rightW == 300'f32
    view = rect(0, 0, 1280, 720)
    discard h.idle()
    h.settle()
    discard h.idle()
    h.settle()
    let splitL2 = h.ui.gui.widgetBounds(widgetId("main/split/left")).get
    check splitL2.x > 270'f32 ## declared sizes restored at full width

  test "tiny window keeps zone minimums instead of going negative":
    var h = start()
    discard h.idle()
    h.settle()
    view = rect(0, 0, 150, 100)
    defer: view = rect(0, 0, 1280, 720)
    for _ in 0 ..< 6:
      discard h.idle()
    h.settle()
    for _ in 0 ..< 3:
      discard h.idle()
    let panel = h.ui.gui.widgetBounds(widgetId("main/panel/explorer"))
    doAssert panel.isSome, "left panel missing at tiny window"
    check panel.get.w >= 110'f32
    check panel.get.w == panel.get.w
    check h.ui.dockSnapshot("main").leftW == 280'f32
    check h.ui.dockSnapshot("main").rightW == 300'f32
    check h.ui.dockSnapshot("main").bottomH == 170'f32
    view = rect(0, 0, 1280, 720)
    discard h.idle()
    h.settle()
    let splitL = h.ui.gui.widgetBounds(widgetId("main/split/left")).get
    check splitL.x > 270'f32

  test "dragging a tab into another zone moves the pane there":
    var h = start()
    discard h.idle()
    h.settle()
    let leftPanel = h.ui.gui.widgetBounds(widgetId("main/panel/explorer")).get
    dragTo(h, "main/tab/preview",
      leftPanel.xy + leftPanel.wh * 0.5'f32)
    h.settle()
    let st = h.ui.dockSnapshot("main")
    check st.panes["preview"].decl.zone == DockZone.Left
    check "preview" in st.order[DockZone.Left]
    check st.active[DockZone.Left] == "preview"
    check st.order[DockZone.Center] == @["canvas"]
    check h.ui.gui.widgetBounds(widgetId("dock-body/preview")).isSome

  test "empty center hides; drag back in via the live drop placeholder":
    var h = start()
    discard h.idle()
    h.settle()
    let leftPanel = h.ui.gui.widgetBounds(widgetId("main/panel/explorer")).get
    let leftCenter = leftPanel.xy + leftPanel.wh * 0.5'f32
    dragTo(h, "main/tab/canvas", leftCenter)
    h.settle()
    dragTo(h, "main/tab/preview", leftCenter)
    h.settle()
    check h.ui.dockSnapshot("main").order[DockZone.Center].len == 0
    let hiddenSlot = h.ui.gui.widgetBounds(
      widgetId("main/pane/center-empty"))
    check hiddenSlot.isNone or hiddenSlot.get.w <= 1'f32 ## hidden center
    ## drag preview toward the hidden center: placeholder appears live
    let start = h.center("main/tab/preview")
    let dest = vec2(640, 360)
    h.pointer = start
    discard h.frame(WidgetInput(pointer: start,
      pressed: some(start), held: true))
    for i in 1 .. 8:
      let p = start + (dest - start) * (i.float32 / 8'f32)
      h.pointer = p
      discard h.frame(WidgetInput(pointer: p, held: true))
    for _ in 0 ..< 10:
      discard h.frame(WidgetInput(pointer: dest, held: true))
    let shownSlot = h.ui.gui.widgetBounds(
      widgetId("main/dragpreview/center"))
    check shownSlot.isSome and shownSlot.get.w > 50'f32
    discard h.frame(WidgetInput(pointer: dest))
    h.settle()
    let st = h.ui.dockSnapshot("main")
    check st.order[DockZone.Center] == @["preview"]
    check st.active[DockZone.Center] == "preview"
    check h.ui.gui.widgetBounds(widgetId("dock-body/preview")).isSome
    let hiddenAgain = h.ui.gui.widgetBounds(
      widgetId("main/pane/center-empty"))
    check hiddenAgain.isNone or hiddenAgain.get.w <= 1'f32

  test "side zones grow to fill the space when center is empty":
    var h = start()
    discard h.idle()
    h.settle()
    let leftPanel = h.ui.gui.widgetBounds(widgetId("main/panel/explorer")).get
    let leftCenter = leftPanel.xy + leftPanel.wh * 0.5'f32
    dragTo(h, "main/tab/canvas", leftCenter)
    h.settle()
    dragTo(h, "main/tab/preview", leftCenter)
    h.settle()
    check h.ui.dockSnapshot("main").order[DockZone.Center].len == 0
    let grownLeft = h.ui.gui.widgetBounds(widgetId("main/panel/preview")).get
    let grownRight = h.ui.gui.widgetBounds(widgetId("main/panel/inspector")).get
    check grownLeft.w > 550'f32 ## was 280 declared: grew into the hidden center
    check grownRight.w > 550'f32 ## was 300 declared: leftover split evenly

  test "tab bar virtualizes and wheel-scrolls when tabs overflow":
    var h = start()
    view = rect(0, 0, 800, 600)
    defer: view = rect(0, 0, 1280, 720)
    proc manyFrame(h: var Harness; input: WidgetInput) =
      nowNs += 16_666_667
      h.ui.gui.runtime.flashes.setLen(0)
      h.ui.beginWidgets(view, view, input)
      var decls: seq[DockPaneDecl] = @[]
      decls.add DockPaneDecl(id: "side", title: "Side", zone: DockZone.Left,
        size: 200'px,
        body: proc(): WidgetNode =
          bodyWidget(currentUi(), "many-body/side", "Side"))
      for i in 0 ..< 50:
        let n = i
        decls.add DockPaneDecl(id: "p" & $n, title: "Pane" & $n,
          zone: DockZone.Center,
          body: proc(): WidgetNode =
            bodyWidget(currentUi(), "many-body/" & $n, "Body " & $n))
      let tree = h.ui.build:
        DockView(h.ui, "many", decls)
      h.ui.gui.resolveOnly(tree)
    proc manyIdle(h: var Harness) =
      manyFrame(h, WidgetInput(pointer: h.pointer))
    proc manySettle(h: var Harness) =
      for i in 0 ..< 240:
        manyIdle(h)
        if h.ui.gui.nextWake().isNone and not h.ui.gui.frameWanted(): break
    proc manyClick(h: var Harness; key: string) =
      let b = h.ui.gui.widgetBounds(widgetId(key))
      doAssert b.isSome, "no bounds for " & key
      let p = b.get.xy + b.get.wh * 0.5'f32
      h.pointer = p
      manyFrame(h, WidgetInput(pointer: p, pressed: some(p), held: true))
      manyFrame(h, WidgetInput(pointer: p))
    manyIdle(h)
    manySettle(h)
    check h.ui.gui.widgetBounds(widgetId("many/tab/p0")).isSome
    check h.ui.gui.widgetBounds(widgetId("many/tab/p49")).isNone
    let panelB = h.ui.gui.widgetBounds(widgetId("many/panel/p0")).get
    let bar = rect(panelB.x, panelB.y - 26'f32, panelB.w, 26'f32)
    h.pointer = bar.xy + bar.wh * 0.5'f32
    for i in 0 ..< 3:
      manyFrame(h, WidgetInput(pointer: h.pointer, wheel: vec2(0, -1)))
    manySettle(h)
    check h.ui.gui.widgetBounds(widgetId("many/tab/p0")).isNone
    check h.ui.gui.widgetBounds(widgetId("many/tab/p24")).isSome
    for i in 0 ..< 60:
      manyFrame(h, WidgetInput(pointer: h.pointer, wheel: vec2(0, -1)))
    manySettle(h)
    check h.ui.gui.widgetBounds(widgetId("many/tab/p49")).isSome
    manyClick(h, "many/tab/p49")
    manySettle(h)
    check h.ui.dockSnapshot("many").active[DockZone.Center] == "p49"

  test "empty top and side drop targets stay open across the entry boundary":
    for zone in [DockZone.Top, DockZone.Left, DockZone.Right]:
      var h = start()
      discard h.idle()
      h.settle()
      case zone
      of Left: discard h.click("main/close/explorer")
      of Right: discard h.click("main/close/inspector")
      else: discard
      h.settle()
      let before = h.ui.gui.widgetBounds(widgetId("main/panel/canvas")).get
      let original = h.ui.dockSnapshot("main")
      let start = h.center("main/tab/preview")
      # The top zone spans the dock, including the space above side panes.
      let entry = case zone
        of Top: vec2(140, 55)
        of Left: vec2(55, 300)
        else: vec2(view.w - 55, 300)
      let inward = case zone
        of Top: vec2(0, 1)
        of Left: vec2(1, 0)
        else: vec2(-1, 0)
      let suffix = case zone
        of Top: "top"
        of Left: "left"
        else: "right"
      let previewId = widgetId("main/dragpreview/" & suffix)
      discard h.frame(WidgetInput(pointer: start,
        pressed: some(start), held: true))
      for _ in 0 ..< 3:
        discard h.frame(WidgetInput(pointer: entry, held: true))
      let shown = h.ui.gui.widgetBounds(previewId)
      require shown.isSome
      let target = h.ui.dockSnapshot("main").tabDropPreview
      let firstSize = if zone == DockZone.Top: shown.get.h else: shown.get.w
      let targetSize = if zone == DockZone.Top: target.h else: target.w
      check firstSize > 0 and firstSize < targetSize
      for i in 0 ..< 60:
        # Pause inside the preview as well as jittering across the
        # smaller entry strip while the button is held.
        let depth = if i < 10: 55'f32
                    elif i mod 2 == 0: 8'f32 else: 12'f32
        let p = entry + inward * depth
        discard h.frame(WidgetInput(pointer: p, held: true))
        let st = h.ui.dockSnapshot("main")
        check st.tabDropOk and st.tabDropZone == zone
        check st.tabDropPreview == target
        let animated = h.ui.gui.widgetBounds(previewId)
        require animated.isSome
        case zone
        of Top: check animated.get.y == target.y
        of Left: check animated.get.x == target.x
        else: check abs(animated.get.x + animated.get.w - view.w) < 0.1'f32
        check h.ui.gui.widgetBounds(widgetId("main/panel/preview")).get == before
      check h.ui.gui.widgetBounds(previewId) == some(target)
      # Release inside the visible highlight, well past the entry strip.
      # Use the release event position even if the sampled pointer is stale.
      let dest = entry + inward * 55'f32
      discard h.frame(WidgetInput(pointer: start, pointerReleased: some(dest)))
      h.settle()
      let st = h.ui.dockSnapshot("main")
      check st.panes["preview"].decl.zone == zone
      check st.order[zone] == @["preview"]
      check (st.leftW, st.topH, st.rightW) ==
        (original.leftW, original.topH, original.rightW)
      check h.ui.gui.widgetBounds(previewId).isNone

  test "leaving the window retracts the dock preview and cancels a release":
    var h = start()
    discard h.idle()
    h.settle()
    let start = h.center("main/tab/preview")
    let dest = vec2(640, 30)
    let preview = widgetId("main/dragpreview/top")
    discard h.frame(WidgetInput(pointer: start, pressed: some(start), held: true))
    for _ in 0 ..< 60:
      discard h.frame(WidgetInput(pointer: dest, held: true))
    let open = h.ui.gui.widgetBounds(preview)
    require open.isSome
    discard h.frame(WidgetInput(pointer: dest, held: true, pointerOutside: true))
    check not h.ui.dockSnapshot("main").tabDropOk
    discard h.frame(WidgetInput(pointer: dest, held: true, pointerOutside: true))
    let retracting = h.ui.gui.widgetBounds(preview)
    require retracting.isSome
    check retracting.get.h < open.get.h
    discard h.frame(WidgetInput(pointer: dest, pointerOutside: true))
    h.settle()
    check h.ui.dockSnapshot("main").panes["preview"].decl.zone == DockZone.Center
    check h.ui.gui.widgetBounds(preview).isNone

  test "Escape cancels a tab drag and the preview closes":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("main/close/explorer")
    h.settle()
    let start = h.center("main/tab/inspector")
    let dest = vec2(14, 300)
    h.pointer = start
    discard h.frame(WidgetInput(pointer: start,
      pressed: some(start), held: true))
    for i in 1 .. 8:
      let p = start + (dest - start) * (i.float32 / 8'f32)
      h.pointer = p
      discard h.frame(WidgetInput(pointer: p, held: true))
    for i in 0 ..< 10:
      discard h.frame(WidgetInput(pointer: dest, held: true))
    let preview = h.ui.gui.widgetBounds(widgetId("main/dragpreview/left"))
    check preview.isSome and preview.get.w > 30'f32
    discard h.frame(WidgetInput(pointer: dest, held: true,
      keys: @[Escape()]))
    h.settle()
    check h.ui.gui.widgetBounds(
      widgetId("main/dragpreview/left")).isNone ## closed back up
    check h.ui.dockSnapshot("main").panes["inspector"].decl.zone == DockZone.Right

  test "closing a tab animates its collapse":
    var h = start()
    discard h.idle()
    h.settle()
    let natural = h.ui.gui.widgetBounds(widgetId("main/tab/canvas")).get
    discard h.click("main/close/canvas")
    h.settle()
    ## settle() runs until quiet; the close animation may already be
    ## done — re-close a fresh pane and sample mid-animation instead
    check h.ui.dockSnapshot("main").closed.len > 0
    var h2 = start()
    discard h2.idle()
    h2.settle()
    discard h2.click("main/close/canvas")
    for i in 0 ..< 3: discard h2.idle()
    let mid = h2.ui.gui.widgetBounds(widgetId("main/tab/canvas"))
    check mid.isSome and mid.get.w < natural.w and mid.get.w > 0'f32
    h2.settle()
    check h2.ui.gui.widgetBounds(widgetId("main/tab/canvas")).isNone

  test "closing the last pane of a zone collapses the zone animated":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("main/close/log")
    for i in 0 ..< 3: discard h.idle()
    let ghost = h.ui.gui.widgetBounds(widgetId("main/ghost/bottom"))
    check ghost.isSome and ghost.get.h < 170'f32 and ghost.get.h > 0'f32
    h.settle()
    check h.ui.gui.widgetBounds(widgetId("main/ghost/bottom")).isNone
    check h.ui.gui.widgetBounds(widgetId("main/panel/log")).isNone



