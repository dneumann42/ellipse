import std/[options, os, sets, strutils, tables, unittest]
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
var layoutDir = getTempDir() / ("ellipse-docklayout-" & $getCurrentProcessId())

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
      DockViewMenu(h.ui, "main-view", "main", layoutsDir = layoutDir)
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

proc hover(h: var Harness; key: string) =
  h.pointer = h.center(key)
  discard h.idle()
  discard h.idle()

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

proc cleanLayouts() =
  if dirExists(layoutDir): removeDir(layoutDir)

suite "dock layouts, presets and the View menu":
  setup:
    cleanLayouts()
  teardown:
    cleanLayouts()

  test "capture/apply/save/load round-trips through a NIF file":
    var h = start()
    discard h.idle()
    h.settle()
    undockDockPane(h.ui, "main", "canvas")
    discard h.click("main/close/log")
    h.settle()
    var layout = h.ui.captureDockLayout("main", "roundtrip")
    layout.leftW = 340
    applyDockLayout(h.ui, "main", layout)
    check saveDockLayoutTo(h.ui, "main", layoutDir, "roundtrip")
    check listDockLayoutNames(layoutDir) == @["roundtrip"]
    var nifText = ""
    for kind, path in walkDir(layoutDir):
      if kind == pcFile and path.endsWith(".nif"):
        nifText = readFile(path)
    check nifText.startsWith("(nifkit\\2Ddata 2")
    check "DockLayout" in nifText
    ## disturb every part, then restore from the saved file
    resetDock(h.ui, "main")
    var other = h.ui.captureDockLayout("main")
    other.leftW = 200
    applyDockLayout(h.ui, "main", other)
    h.settle()
    check not h.ui.dockSnapshot("main").panes["canvas"].float
    check h.ui.dockSnapshot("main").leftW == 200'f32
    check loadDockLayoutFrom(h.ui, "main", layoutDir, "roundtrip")
    h.settle()
    let st = h.ui.dockSnapshot("main")
    check st.panes["canvas"].float
    check "log" in st.closed
    check st.leftW == 340'f32
    check h.ui.gui.widgetBounds(widgetId("dock-body/preview")).isSome ## center fell back to preview tab
    check h.ui.gui.widgetBounds(widgetId("dock-body/log")).isNone
    check h.ui.gui.widgetBounds(widgetId("dock-body/explorer")).isSome
    check not loadDockLayoutFrom(h.ui, "main", layoutDir, "missing")

  test "presets rearrange panes":
    var h = start()
    discard h.idle()
    h.settle()
    applyDockPreset(h.ui, "main", DockPreset.Focus)
    h.settle()
    check "explorer" in h.ui.dockSnapshot("main").closed
    check h.ui.gui.widgetBounds(widgetId("dock-body/explorer")).isNone
    check h.ui.gui.widgetBounds(widgetId("dock-combo")).isSome
    applyDockPreset(h.ui, "main", DockPreset.Default)
    h.settle()
    check h.ui.dockSnapshot("main").closed.len == 0
    check h.ui.gui.widgetBounds(widgetId("dock-body/explorer")).isSome
    applyDockPreset(h.ui, "main", DockPreset.Floating)
    h.settle()
    let st = h.ui.dockSnapshot("main")
    check st.panes["explorer"].float
    check not st.panes["canvas"].float
    applyDockPreset(h.ui, "main", DockPreset.Sides)
    h.settle()
    check "log" in h.ui.dockSnapshot("main").closed
    check not h.ui.dockSnapshot("main").panes["explorer"].float

  test "View menu Not-docked submenu restores a floating pane":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("main/undock/inspector")
    h.settle()
    check h.ui.dockSnapshot("main").panes["inspector"].float
    discard h.click("main-view")
    h.settle()
    h.hover("main-view/2") ## "Not docked" submenu row
    check h.ui.gui.widgetBounds(widgetId("main-view/2/0")).isSome
    discard h.click("main-view/2/0")
    h.settle()
    check not h.ui.dockSnapshot("main").panes["inspector"].float
    check h.ui.gui.widgetBounds(widgetId("dock-body/inspector")).isSome

  test "View menu Presets submenu applies Focus center":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("main-view")
    h.settle()
    h.hover("main-view/0") ## "Presets" submenu row
    check h.ui.gui.widgetBounds(widgetId("main-view/0/1")).isSome
    discard h.click("main-view/0/1")
    h.settle()
    check "explorer" in h.ui.dockSnapshot("main").closed
    check h.ui.gui.widgetBounds(widgetId("dock-body/explorer")).isNone
    check h.ui.gui.widgetBounds(widgetId("dock-combo")).isSome

  test "View menu save dialog writes a layout and Load restores it":
    var h = start()
    discard h.idle()
    h.settle()
    var wide = h.ui.captureDockLayout("main")
    wide.leftW = 340
    applyDockLayout(h.ui, "main", wide)
    discard h.click("main-view")
    h.settle()
    discard h.click("main-view/6") ## "Save layout..."
    h.settle()
    check h.ui.gui.widgetBounds(widgetId("main-view/save-name")).isSome
    h.ui.docks[widgetId("main")].viewSaveText := "mine"
    discard h.idle()
    discard h.click("main-view/save-btn")
    h.settle()
    check listDockLayoutNames(layoutDir) == @["mine"]
    check h.ui.gui.widgetBounds(widgetId("main-view/save-name")).isNone
    ## rearrange, then load "mine" back through the menu
    applyDockPreset(h.ui, "main", DockPreset.Focus)
    var narrow = h.ui.captureDockLayout("main")
    narrow.leftW = 200
    applyDockLayout(h.ui, "main", narrow)
    h.settle()
    check h.ui.dockSnapshot("main").leftW == 200'f32
    discard h.click("main-view")
    h.settle()
    h.hover("main-view/7") ## "Load layout" submenu row
    check h.ui.gui.widgetBounds(widgetId("main-view/7/0")).isSome
    discard h.click("main-view/7/0")
    h.settle()
    check h.ui.dockSnapshot("main").leftW == 340'f32
    check h.ui.gui.widgetBounds(widgetId("dock-body/explorer")).isSome

  test "View menu restores a closed pane from Not-docked":
    var h = start()
    discard h.idle()
    h.settle()
    discard h.click("main/close/log")
    h.settle()
    check "log" in h.ui.dockSnapshot("main").closed
    discard h.click("main-view")
    h.settle()
    h.hover("main-view/2")
    discard h.click("main-view/2/0")
    h.settle()
    check h.ui.dockSnapshot("main").closed.len == 0
    check h.ui.gui.widgetBounds(widgetId("dock-body/log")).isSome

  test "View menu and save popover paint (headless render)":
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
        "assets/fonts/dejavu/DejaVuSans-Symbols.ttf")], icons = [readFile(currentSourcePath.parentDir / ".." /
        "assets/fonts/lucide/lucide.ttf")])
    h.ui.gui.debug = false
    discard h.idle()
    h.settle()
    discard h.click("main-view")
    h.settle()
    discard h.click("main-view/6") ## "Save layout..." opens the popover
    h.settle()
    let field = h.ui.gui.widgetBounds(widgetId("main-view/save-name"))
    check field.isSome
    let pixels = h.artist.readPixels(h.canvas)
    proc pixelAt(x, y: float32): ColorRGBX =
      pixels[int(y) * 1280 + int(x)]
    proc far(c: ColorRGBX; ink: chroma.Color): bool =
      let d = proc(v: float32; b: uint8): float32 =
        abs(v * 255'f32 - b.float32)
      d(ink.r, c.r) > 14 or d(ink.g, c.g) > 14 or d(ink.b, c.b) > 14
    let f = field.get
    ## popover padding left of the name field paints theme.panel
    check not far(pixelAt(f.x - 4, f.y + f.h * 0.5'f32), h.ui.theme.panel)
    ## the name field itself is painted (not the window background)
    check far(pixelAt(f.x + f.w * 0.5'f32, f.y + f.h * 0.5'f32),
      h.ui.theme.background)
    ## the open View trigger is painted too
    let trig = h.ui.gui.widgetBounds(widgetId("main-view")).get
    check far(pixelAt(trig.x + trig.w * 0.5'f32, trig.y + trig.h * 0.5'f32),
      h.ui.theme.background)

suite "tabstrip paint":
  test "segmented track: accent active segment over a field track":
    doAssert initEllipseVideo(offscreen = true), $getError()
    defer: sdl3.quit()
    var ui = newWidgetUi()
    ui.theme = darkWidgets()
    ui.gui.debug = false
    nowNs = 0
    ui.gui.runtime.clock.source = proc(): int64 = nowNs
    let artist = createArtist2D(nil, vec2(640, 200))
    defer: artist.close()
    let canvas = artist.createCanvas(640, 200)
    ui.font = artist.loadWidgetFontData(
      readFile(currentSourcePath.parentDir / ".." /
        "assets/fonts/inter/Inter-Regular.ttf"),
      [readFile(currentSourcePath.parentDir / ".." /
        "assets/fonts/dejavu/DejaVuSans-Symbols.ttf")], icons = [readFile(currentSourcePath.parentDir / ".." /
        "assets/fonts/lucide/lucide.ttf")])
    var sel = 1
    proc frame(input: WidgetInput) =
      nowNs += 16_666_667
      ui.beginWidgets(rect(0, 0, 640, 200), rect(0, 0, 640, 200), input)
      let tree = ui.build:
        column(gap = 0'px):
          TabStrip("tabs", ["Props", "Events", "Children", "Source"], sel)
      artist.beginFrame()
      discard ui.gui.renderDamage(artist, canvas, tree,
        some(ui.theme.background))
      artist.endFrame()
    for i in 0 ..< 60:
      frame(WidgetInput(pointer: vec2(-1, -1)))
    let seg0 = ui.gui.widgetBounds(widgetId("tabs/0")).get
    let seg1 = ui.gui.widgetBounds(widgetId("tabs/1")).get
    let seg2 = ui.gui.widgetBounds(widgetId("tabs/2")).get
    check seg1.h == 24'f32 ## segments inset in the 28px track
    check abs((seg0.x + seg0.w + 2'f32) - seg1.x) < 0.5'f32 ## 2px gaps over the track
    check abs((seg1.x + seg1.w + 2'f32) - seg2.x) < 0.5'f32
    ## equal shares of the stretched track width (636 - 3 gaps) / 4
    check abs(seg0.w - seg2.w) < 0.5'f32
    check abs(seg1.w - seg2.w) < 0.5'f32
    check abs(seg0.w - 157.5'f32) < 1'f32
    var pixels = artist.readPixels(canvas)
    proc pixelAt(x, y: float32): ColorRGBX =
      pixels[int(y) * 640 + int(x)]
    proc far(c: ColorRGBX; ink: chroma.Color): bool =
      let d = proc(v: float32; b: uint8): float32 =
        abs(v * 255'f32 - b.float32)
      d(ink.r, c.r) > 14 or d(ink.g, c.g) > 14 or d(ink.b, c.b) > 14
    let midY = seg1.y + seg1.h * 0.5'f32
    ## active segment corner is solid accent (inside, clear of the glyph)
    check not far(pixelAt(seg1.x + 3, seg1.y + 3), ui.theme.accent)
    ## inactive segment corner shows the track field through it
    check not far(pixelAt(seg0.x + 3, seg0.y + 3), ui.theme.field)
    check far(pixelAt(seg0.x + 3, seg0.y + 3), ui.theme.accent)
    ## the 2px gap between segments is track field, not panel/background
    check not far(pixelAt(seg0.x + seg0.w + 1, midY), ui.theme.field)
    ## the Row id carries the content-box bounds inside the padding,
    ## and the painted track extends back over the padding ring
    let track = ui.gui.widgetBounds(widgetId("tabs")).get
    check abs(seg0.x - track.x) < 0.5'f32
    check abs(seg0.y - track.y) < 0.5'f32
    check abs(track.h - 24'f32) < 0.5'f32
    check not far(pixelAt(seg0.x - 1, midY), ui.theme.field)
    check not far(pixelAt(seg1.x + seg1.w * 0.5'f32, seg1.y - 1), ui.theme.field)

    # The same accent crosses the gap as a continuous shape, then lands.
    let seg2Center = seg2.xy + seg2.wh * 0.5'f32
    frame(WidgetInput(pointer: seg2Center, pressed: some(seg2Center), held: true))
    check sel == 2
    check ui.gui.nextWake().isSome
    frame(WidgetInput(pointer: seg2Center, pointerReleased: some(seg2Center)))
    for _ in 2 .. 5:
      frame(WidgetInput(pointer: vec2(-1, -1)))
    pixels = artist.readPixels(canvas)
    check not far(pixelAt(seg1.x + seg1.w + 1, midY), ui.theme.accent)
    check far(pixelAt(seg1.x + 3, seg1.y + 3), ui.theme.accent)
    check far(pixelAt(seg2.x + seg2.w - 3, seg2.y + 3), ui.theme.accent)
    for _ in 1 .. 20:
      frame(WidgetInput(pointer: vec2(-1, -1)))
    pixels = artist.readPixels(canvas)
    check far(pixelAt(seg1.x + 3, seg1.y + 3), ui.theme.accent)
    check not far(pixelAt(seg2.x + 3, seg2.y + 3), ui.theme.accent)
    check ui.gui.nextWake().isNone

    ui.gui.setAnimationsEnabled(false)
    frame(WidgetInput(pointer: vec2(-1, -1), keys: @[Tab(shift: true)]))
    frame(WidgetInput(pointer: vec2(-1, -1), keys: @[Enter()]))
    check sel == 1
    pixels = artist.readPixels(canvas)
    check not far(pixelAt(seg1.x + 3, seg1.y + 3), ui.theme.accent)
    check far(pixelAt(seg2.x + 3, seg2.y + 3), ui.theme.accent)
    check ui.gui.nextWake().isNone
