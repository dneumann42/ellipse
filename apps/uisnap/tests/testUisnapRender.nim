import std/[unittest, os, options, sets, strutils]
import sdl3
import ellipse/ui/widgets
import ellipse/platform/video
import ellipse/uisnap/uisnap
import uisnap/model/[types, editor]
import uisnap/model/project
import uisnap/controller/[uiState, runtime]
import ellipse/streaming/client
import ellipse/streaming/remoteView
import uisnap/views/editorApp

const sample = """
widget Header(t: string) -> WidgetNode {.category = "layout", Region.}:
  row([Label(t, size = 26), Badge("new")])

widget Actions(g: int) -> WidgetNode {.Region.}:
  Button(widgetId("a/save"), "Save", width = 120):
    event Pressed:
      discard
"""

type Harness = object
  ui: WidgetUi
  m: EditorModel
  st: EditorUiState
  rt: HotloadRuntime
  pointer: Vec2
  artist: Artist2D
  canvas: Canvas
  view: bumpy.Rect

var nowNs: int64

proc frame(h: var Harness; input: WidgetInput) =
  nowNs += 16_666_667
  h.ui.gui.runtime.flashes.setLen(0)
  h.ui.beginWidgets(h.view, h.view, input)
  let tree = h.ui.build:
    EditorApp(h.m, h.st, h.rt, nil)
  if h.artist != nil:
    h.artist.beginFrame()
    discard h.ui.gui.renderDamage(h.artist, h.canvas, tree,
                                  some(h.ui.theme.background))
    h.artist.endFrame()
  else:
    h.ui.gui.resolveOnly(tree)

proc idleFrame(h: var Harness) =
  h.frame(WidgetInput(pointer: h.pointer))

proc settle(h: var Harness) =
  for i in 0 ..< 240:
    h.idleFrame()
    if h.ui.gui.nextWake().isNone and not h.ui.gui.frameWanted():
      break

proc center(h: Harness; key: string): Vec2 =
  let bounds = h.ui.gui.widgetBounds(widgetId(key))
  doAssert bounds.isSome, "no bounds for " & key
  bounds.get.xy + bounds.get.wh * 0.5'f32

proc click(h: var Harness; key: string) =
  let point = h.center(key)
  h.pointer = point
  h.frame(WidgetInput(pointer: point, pressed: some(point), held: true))
  h.frame(WidgetInput(pointer: point))

proc startHarness(): Harness =
  nowNs = 0
  result.view = rect(0, 0, 1280, 720)
  result.m = initEditorModel()
  result.st = initEditorUiState()
  openSource(result.m, result.st, sample, "sample.nim")
  doAssert initEllipseVideo(offscreen = true), $getError()
  result.ui = newWidgetUi()
  result.ui.theme = darkWidgets()
  result.ui.gui.runtime.clock.source = proc(): int64 = nowNs
  result.ui.gui.debug = true
  result.pointer = vec2(-1, -1)
  result.artist = createArtist2D(nil, vec2(1280, 720))
  result.canvas = result.artist.createCanvas(1280, 720)
  result.ui.font = result.artist.loadWidgetFontData(
    readFile(currentSourcePath.parentDir / ".." / ".." / ".." /
      "assets/fonts/inter/Inter-Regular.ttf"),
    [readFile(currentSourcePath.parentDir / ".." / ".." / ".." /
      "assets/fonts/dejavu/DejaVuSans-Symbols.ttf")],
    icons = [readFile(currentSourcePath.parentDir / ".." / ".." / ".." /
      "assets/fonts/lucide/lucide.ttf")])
  result.ui.gui.debug = false

proc inView(h: Harness; key: string): bool =
  let b = h.ui.gui.widgetBounds(widgetId(key))
  b.isSome and b.get.x >= -0.5'f32 and b.get.y >= -0.5'f32 and
    b.get.x + b.get.w <= h.view.w + 1.5'f32 and
    b.get.y + b.get.h <= h.view.h + 1.5'f32

suite "uisnap render":
  test "minimal tree paints, then editor paints and inserts":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    ## minimal tree first: proves artist/readback pipeline in this harness
    proc miniFrame(h: var Harness) =
      nowNs += 16_666_667
      h.ui.gui.runtime.flashes.setLen(0)
      h.ui.beginWidgets(h.view, h.view, WidgetInput(pointer: h.pointer))
      let tree = h.ui.build:
        column([Label("hello uisnap", size = 26, height = 40),
                Button(widgetId("mini/btn"), "MiniButton")])
      h.artist.beginFrame()
      discard h.ui.gui.renderDamage(h.artist, h.canvas, tree,
                                    some(h.ui.theme.background))
      h.artist.endFrame()
    miniFrame(h)
    h.ui.gui.damageAll()
    miniFrame(h)
    let px0 = h.artist.readPixels(h.canvas)
    var miniColors: HashSet[ColorRGBX]
    for q in px0: miniColors.incl q
    check miniColors.len > 3
    h.idleFrame()
    h.settle()
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/newproj")).isSome
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/resetdock")).isSome
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/pal/Label")).isSome
    let before = renderDoc(h.m.doc)
    h.click("uisnap/pal/Header")
    h.settle()
    check "Header" in renderDoc(h.m.doc)
    check renderDoc(h.m.doc) != before
    h.ui.gui.damageAll()
    h.idleFrame()
    h.settle()
    h.ui.gui.damageAll()
    h.idleFrame()
    let pixels = h.artist.readPixels(h.canvas)
    var raw = newString(pixels.len * 4)
    for i, p in pixels:
      raw[i * 4] = char(p.r)
      raw[i * 4 + 1] = char(p.g)
      raw[i * 4 + 2] = char(p.g)
      raw[i * 4 + 3] = char(p.a)
    writeFile("/tmp/opencode/uisnap.rgba", raw)
    var nonBg = 0
    var seen: HashSet[ColorRGBX]
    let bgPixel = pixels[0]
    for p in pixels:
      if p != bgPixel:
        inc nonBg
      seen.incl p
    check nonBg > 50_000
    check seen.len > 24

  test "editor stays inside the window at smaller sizes and still inserts":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    h.idleFrame()
    h.settle()
    for (w, ht) in [(800'f32, 600'f32), (560'f32, 480'f32)]:
      h.view = rect(0, 0, w, ht)
      h.pointer = vec2(-1, -1)
      h.idleFrame()
      h.settle()
      h.idleFrame()
      h.settle()
      for key in ["uisnap/newproj", "uisnap/resetdock", "uisnap/save",
                  "uisnap/gsearch", "uisnap-dock/pane/canvas",
                  "uisnap-dock/pane/gallery", "uisnap-dock/pane/inspector",
                  "uisnap-dock/pane/problems"]:
        doAssert h.inView(key), key & " outside " & $w & "x" & $ht
      let galB = h.ui.gui.widgetBounds(
        widgetId("uisnap-dock/pane/gallery")).get
      let inspB = h.ui.gui.widgetBounds(
        widgetId("uisnap-dock/pane/inspector")).get
      doAssert inspB.x - (galB.x + galB.w) > 100'f32,
        "canvas squeezed away at " & $w
      let before = renderDoc(h.m.doc)
      h.click("uisnap/pal/Header")
      h.settle()
      check renderDoc(h.m.doc) != before

  test "undock floats a pane and resetDock brings it back":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    h.idleFrame()
    h.settle()
    h.click("uisnap-dock/undock/inspector")
    h.settle()
    check h.ui.dockSnapshot("uisnap-dock").panes["inspector"].float
    resetDock(h.ui, "uisnap-dock")
    h.settle()
    check not h.ui.dockSnapshot("uisnap-dock").panes["inspector"].float

  test "typing in the finder search filters without duplicate widget ids":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    h.idleFrame()
    h.settle()
    proc typeText(h: var Harness; text: string) =
      h.click("uisnap/gsearch")
      for c in text:
        h.frame(WidgetInput(pointer: h.pointer,
          keys: @[KeyEvent(kind: Text, text: $c)]))
        h.idleFrame()
      h.settle()
    for query in ["sidebar", "button", "s", ""]:
      h.st.gallerySearch := query
      h.idleFrame()
      h.settle()
    h.st.gallerySearch := ""
    h.idleFrame()
    h.settle()
    typeText(h, "button")
    check h.st.gallerySearch.value == "button"
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/pal/Button")).isSome
    typeText(h, "s")
    check h.st.gallerySearch.value == "buttons"
    h.st.gallerySearch := "s"
    h.idleFrame()
    h.settle()
    typeText(h, "idebar")
    check h.st.gallerySearch.value == "sidebar"
    h.st.gallerySearch := ""
    h.idleFrame()
    h.settle()
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/pal/Label")).isSome
    ## search stays pinned above the scroll area while scrolling,
    ## and the list really scrolls (content moves under the wheel)
    let searchY = h.ui.gui.widgetBounds(widgetId("uisnap/gsearch")).get.y
    let labelY0 = h.ui.gui.widgetBounds(widgetId("uisnap/pal/Label")).get.y
    h.pointer = h.center("uisnap/pal/Header")
    h.frame(WidgetInput(pointer: h.pointer, wheel: vec2(0, -300)))
    for i in 0 ..< 6:
      h.idleFrame()
    h.settle()
    let labelY1 = h.ui.gui.widgetBounds(widgetId("uisnap/pal/Label")).get.y
    check labelY1 < labelY0 - 100'f32
    check h.inView("uisnap/gsearch")
    check abs(h.ui.gui.widgetBounds(widgetId("uisnap/gsearch")).get.y -
      searchY) < 1.0'f32
    h.frame(WidgetInput(pointer: h.pointer, wheel: vec2(0, 300)))
    for i in 0 ..< 6:
      h.idleFrame()
    h.settle()
    check h.inView("uisnap/gsearch")
    check abs(h.ui.gui.widgetBounds(widgetId("uisnap/gsearch")).get.y -
      searchY) < 1.0'f32
    typeText(h, "button")
    check h.st.gallerySearch.value.endsWith("button")

  test "dragging a finder item onto the canvas inserts it":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    ## fake canvas session so CanvasPane builds the canvasKey region
    h.rt.session = RemoteSession(path: "/nonexistent.sock", fd: -1,
      frameWatched: watched(0'u32), editorStateWatched: watched(0'u32),
      connected: false)
    registerRemoteSession(widgetId(canvasKey), h.rt.session)
    h.rt.socketPath = "/nonexistent.sock"
    # select the root container-ish call: first flat call (row in Header)
    h.m.selectedPath := @[0]
    h.idleFrame()
    h.settle()
    doAssert h.ui.gui.widgetBounds(widgetId(canvasKey)).isSome
    let before = renderDoc(h.m.doc)
    let fromP = h.center("uisnap/pal/Button")
    let toP = h.center(canvasKey)
    h.pointer = fromP
    h.frame(WidgetInput(pointer: fromP, pressed: some(fromP), held: true))
    check h.st.drag.active
    check h.st.drag.name == "Button"
    for i in 1 .. 6:
      let p = fromP + (toP - fromP) * (i.float32 / 6'f32)
      h.pointer = p
      h.frame(WidgetInput(pointer: p, held: true))
    check h.st.drag.active
    h.frame(WidgetInput(pointer: toP))
    h.settle()
    check not h.st.drag.active
    check renderDoc(h.m.doc) != before
    var inserted = false
    for fc in h.m.flatCalls:
      if fc.name == "Button":
        inserted = true
    check inserted

  test "poll finalizes a drag drop FinderItem missed":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    h.rt.session = RemoteSession(path: "/nonexistent.sock", fd: -1,
      frameWatched: watched(0'u32), editorStateWatched: watched(0'u32),
      connected: false)
    registerRemoteSession(widgetId(canvasKey), h.rt.session)
    h.rt.socketPath = "/nonexistent.sock"
    h.idleFrame()
    h.settle()
    doAssert h.ui.gui.widgetBounds(widgetId(canvasKey)).isSome
    let toP = h.center(canvasKey)
    h.st.drag = DragState(active: true, name: "Button",
      itemId: widgetId("uisnap/pal/Button"), fromX: 10, fromY: 10,
      x: toP.x, y: toP.y, wasHeld: true)
    pollRuntime(h.rt, h.m, h.st, h.ui, nil)
    check h.st.dragDropKind == dragDropped
    check not h.st.drag.active
    h.idleFrame()
    h.settle()
    var buttons = 0
    for fc in h.m.flatCalls:
      if fc.name == "Button":
        inc buttons
    check buttons == 1

  test "open project through dialog and picked-path flow":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    let parent = "/tmp/opencode/uisnap-open-test"
    createDir(parent)
    let (ok, error, root) = forgeUisnapProject("openapp", parent)
    check ok
    check error.len == 0
    h.idleFrame()
    h.settle()
    h.click("uisnap/newproj")
    h.settle()
    h.click("uisnap/projtab/1")
    h.settle()
    h.st.newParent := root
    h.idleFrame()
    h.settle()
    h.click("uisnap/openproj")
    h.settle()
    check h.m.projectName == "openapp"
    check not h.st.showNewForm.value
    ## picker-result flow: picked path for the new-project parent
    ## (mirrors runtime poll: set pickedPath + bump pickSeq)
    h.st.pickFor = fptNewParent
    h.st.pickedPath = parent
    h.st.pickSeq := h.st.pickSeq.value + 1
    h.idleFrame()
    h.settle()
    check h.st.newParent.value == parent
    check h.st.pickFor == fptNone
    if h.rt.supervisor != nil:
      h.rt.supervisor.stop()
    removeDir(parent)

  test "new/open project dialog: tabs, browse, create and cancel":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    h.idleFrame()
    h.settle()
    h.click("uisnap/newproj")
    h.settle()
    check h.st.showNewForm.value
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/newname")).isSome
    check h.inView("uisnap/newname")
    check h.inView("uisnap/createproj")
    h.ui.gui.damageAll()
    h.idleFrame()
    h.settle()
    block:
      let pixels = h.artist.readPixels(h.canvas)
      var raw = newString(pixels.len * 4)
      for i, p in pixels:
        raw[i * 4] = char(p.r)
        raw[i * 4 + 1] = char(p.g)
        raw[i * 4 + 2] = char(p.g)
        raw[i * 4 + 3] = char(p.a)
      writeFile("/tmp/opencode/uisnap-dialog.rgba", raw)
    ## browse with no window (harness): graceful status, no crash
    h.click("uisnap/browse-newparent")
    h.settle()
    check "folder picker unavailable" in h.m.status
    ## open tab, browse there too
    h.click("uisnap/projtab/1")
    h.settle()
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/openpath")).isSome
    h.click("uisnap/browse-open")
    h.settle()
    check "folder picker unavailable" in h.m.status
    ## back to new tab, create a project through the dialog
    h.click("uisnap/projtab/0")
    h.settle()
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/newname")).isSome
    let parent = "/tmp/opencode/uisnap-dialog-test"
    createDir(parent)
    h.st.newName := "dialogapp"
    h.st.newParent := parent
    h.idleFrame()
    h.settle()
    h.click("uisnap/createproj")
    h.settle()
    check h.m.projectName == "dialogapp"
    check not h.st.showNewForm.value
    if h.rt.supervisor != nil:
      h.rt.supervisor.stop()
    removeDir(parent)
    ## reopen and cancel via the footer button
    h.click("uisnap/newproj")
    h.settle()
    check h.st.showNewForm.value
    h.click("uisnap/projcancel")
    h.settle()
    check not h.st.showNewForm.value
