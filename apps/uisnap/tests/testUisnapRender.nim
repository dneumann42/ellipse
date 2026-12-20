import std/[unittest, hashes, monotimes, os, options, osproc, sequtils, sets, strutils, tempfiles]
import sdl3
import ellipse/ui/widgets
import ellipse/platform/video
import ellipse/platform/fdwatch
import ellipse/uisnap/uisnap
import uisnap/model/[types, editor, editing, selection, inspector, lookup]
import uisnap/model/project
import uisnap/controller/[uiState, runtime, projectSession, inspectorEdits]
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

proc frame(h: var Harness; input: WidgetInput; pollDrag = false) =
  nowNs += 16_666_667
  pollInspectorEdits(h.m, h.st, h.ui.gui, nowNs)
  h.ui.gui.runtime.flashes.setLen(0)
  h.ui.beginWidgets(h.view, h.view, input)
  if pollDrag: pollRuntime(h.rt, h.m, h.st, h.ui, h.artist)
  let tree = h.ui.build:
    EditorApp(h.m, h.st, h.rt, h.artist)
  if h.artist != nil:
    h.artist.beginFrame()
    discard h.ui.gui.renderDamage(h.artist, h.canvas, tree,
                                  some(h.ui.theme.background))
    h.artist.endFrame()
  else:
    h.ui.gui.resolveOnly(tree)

proc idleFrame(h: var Harness) =
  h.frame(WidgetInput(pointer: h.pointer))

proc waitForPreview(h: var Harness; previousPid = 0;
                    previousConnection = 0'i64; previousFrame = 0'u32;
                    matches: proc(): bool = nil): bool =
  # Exercise redraws from runtime deadlines and file-descriptor wakes
  # without injecting pointer, resize, or other window events.
  h.ui.gui.runtime.clock.source = proc(): int64 = getMonoTime().ticks
  let deadline = getMonoTime().ticks + 45_000_000_000'i64
  while getMonoTime().ticks < deadline and not h.rt.supervisor.failed():
    if h.rt.session != nil and h.rt.session.hasFrame and not h.rt.session.closed and
        h.rt.lastReconnectTicks > previousConnection and
        h.rt.session.frameSeq() > previousFrame and
        h.rt.supervisor.serverRunning() and
        h.rt.supervisor.server.processID() != previousPid and
        h.ui.gui.widgetBounds(widgetId(canvasKey & "/content")).isSome and
        (matches == nil or matches()):
      return true
    let due = min(deadline, h.ui.gui.nextWake().get(deadline))
    let timeout = if h.ui.gui.frameWanted(): 0
                  else: max(0'i64, (due - getMonoTime().ticks + 999_999) div 1_000_000)
    var event: Event
    let ready = waitEventTimeout(event, cint(timeout))
    let fdReady = ready and event.type == EVENT_USER and event.user.code == fdWakeCode
    if fdReady:
      runReadyFds()
    if fdReady or h.ui.gui.frameWanted():
      pollRuntime(h.rt, h.m, h.st, h.ui, h.artist)
      h.idleFrame()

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

proc pickToolbarMenuItem(h: var Harness; menu, index: string) =
  ## open a toolbar menu, then click item `index` in its popover.
  ## Idle frames first: the popover layer's bounds lag a frame, and
  ## a press before they register reads as a click outside.
  h.click(menu)
  h.settle()
  for i in 0 ..< 12:
    h.idleFrame()
  h.settle()
  doAssert h.ui.gui.widgetBounds(
    widgetId(menu & "/" & index)).isSome, menu & "/" & index
  h.click(menu & "/" & index)
  h.settle()

proc dragToCanvas(h: var Harness; key: string) =
  ## press on a finder row, travel in held steps, release over the
  ## canvas: the only path that inserts from the palette
  let fromP = h.center(key)
  let toP = h.center(canvasKey)
  h.pointer = fromP
  h.frame(WidgetInput(pointer: fromP, pressed: some(fromP), held: true))
  for i in 1 .. 6:
    let p = fromP + (toP - fromP) * (i.float32 / 6'f32)
    h.pointer = p
    h.frame(WidgetInput(pointer: p, held: true))
  h.frame(WidgetInput(pointer: toP))
  h.settle()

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
  result.ui.codeFont = result.artist.loadWidgetFontData(
    readFile(currentSourcePath.parentDir / ".." / ".." / ".." /
      "assets/fonts/liberation-mono/LiberationMono-Regular.ttf"))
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
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/menu/file")).isSome
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/menu/help")).isSome
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/newproj")).isNone
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/resetdock")).isNone
    h.st.gallerySearch := "label"
    h.idleFrame()
    h.settle()
    let before = renderDoc(h.m.doc)
    h.dragToCanvas("uisnap/finder-tree/pal/Label")
    h.settle()
    check "Label(id = widgetId(\"uisnap/0-label\"))" in renderDoc(h.m.doc)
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
      for key in ["uisnap/menu/file", "uisnap/menu/help", "uisnap/save",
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
      h.st.gallerySearch := "label"
      h.idleFrame()
      h.settle()
      let before = renderDoc(h.m.doc)
      h.dragToCanvas("uisnap/finder-tree/pal/Label")
      h.settle()
      check renderDoc(h.m.doc) != before

  test "finder tree shows one project root and the Children tab selects a parent":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    openSource(h.m, h.st, viewsSource, "views.nim")
    h.idleFrame()
    h.settle()
    check h.m.doc.tops[h.m.selectedTop.value].widgetName == "RootView"
    check h.ui.gui.widgetBounds(widgetId("uisnap/finder-tree/root")).isSome
    check h.ui.gui.widgetBounds(widgetId("uisnap/finder-tree/pal/BaseContainer")).isNone
    check h.ui.gui.widgetBounds(widgetId("uisnap/finder-tree/pal/RootView")).isNone
    ## library categories start collapsed; search still expands matches
    check h.ui.gui.widgetBounds(widgetId("uisnap/finder-tree/pal/Button")).isNone
    check h.ui.gui.widgetBounds(widgetId("uisnap/finder-tree/pal/Switch")).isNone
    check h.st.finderSelected == "root"
    h.click("uisnap/finder-tree/category/Project components")
    h.settle()
    check h.ui.gui.widgetBounds(widgetId("uisnap/finder-tree/pal/BaseContainer")).isSome
    check h.st.finderSelected == "root"
    h.click("uisnap/finder-tree/category/Project components")
    h.settle()
    selectPath(h.m, h.st, @[0, 0])
    h.click("uisnap/insp/2")
    h.settle()
    h.click("uisnap/inspect-parent")
    h.settle()
    check h.m.selectedPath.value == @[0]
    check h.st.inspTab.value == 2
    check h.ui.gui.widgetBounds(widgetId("uisnap/inspect-parent")).isNone
    h.click("uisnap/project-root")
    h.settle()
    h.click("uisnap/project-root/0")
    h.settle()
    check h.m.doc.tops[h.m.selectedTop.value].widgetName == "BaseContainer"
    check h.st.finderSelected == "root"

  test "pool switch bool toggles from the inspector checkbox":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    openSource(h.m, h.st, viewsSource, "views.nim")
    h.idleFrame()
    h.settle()
    h.st.gallerySearch := "switch"
    h.idleFrame()
    h.settle()
    h.dragToCanvas("uisnap/finder-tree/pal/Switch")
    check "Switch" in renderDoc(h.m.doc)
    h.idleFrame()
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/propbool/on")).isSome
    h.click("uisnap/propbool/on")
    nowNs += 500_000_000
    h.idleFrame()
    h.settle()
    check "uisnapVarBoolInit(0, true)" in renderDoc(h.m.doc)

  test "widget tree in left split expands nodes; props live in inspector":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    let src = """
widget RootView() -> WidgetNode {.Region.}:
  Column([Row([Label("hi"), Button(widgetId("a/b"), "Go", width = 120)]),
    Label("tail")], gap = 8'px)
"""
    openSource(h.m, h.st, src, "sample.nim")
    selectPath(h.m, h.st, @[0])
    h.idleFrame()
    h.settle()
    ## the tree sits below the finder in the left split view; the
    ## right dock zone holds only the inspector tab
    check h.ui.gui.widgetBounds(
      widgetId("uisnap-dock/tab/tree")).isNone
    check h.ui.gui.widgetBounds(
      widgetId("uisnap-dock/tab/inspector")).isSome
    let finderB = h.ui.gui.widgetBounds(widgetId("uisnap/finder-list")).get
    let dividerB = h.ui.gui.widgetBounds(
      widgetId("uisnap/left-split/divider")).get
    let treeB = h.ui.gui.widgetBounds(widgetId("uisnap/tree-list")).get
    check finderB.y < dividerB.y
    check dividerB.y < treeB.y
    h.idleFrame()
    h.settle()
    check h.ui.gui.widgetBounds(widgetId("uisnap/tree/0")).isSome
    ## Column is selected but collapsed: Row below it is not
    ## rendered; no props form hangs below the tree — the gap
    ## field lives in the inspector instead
    check h.ui.gui.widgetBounds(
      widgetId("uisnap/tree/0/0")).isNone
    check h.ui.gui.widgetBounds(
      widgetId("uisnap/treeprop/gap")).isNone
    check h.ui.gui.widgetBounds(
      widgetId("uisnap/prop/gap")).isSome
    ## click Column: expands it (children appear below in the tree)
    h.click("uisnap/tree/0")
    h.settle()
    check h.m.selectedPath.value == @[0]
    check h.ui.gui.widgetBounds(
      widgetId("uisnap/treeprop/gap")).isNone
    check h.ui.gui.widgetBounds(
      widgetId("uisnap/tree/0/0")).isSome
    ## select the nested Row: its props form (justify combo) sits
    ## in the inspector and its children rows appear in the tree page
    h.click("uisnap/tree/0/0")
    h.settle()
    check h.m.selectedPath.value == @[0, 0]
    check h.ui.gui.widgetBounds(
      widgetId("uisnap/prop/justify")).isSome
    ## select the deep Button and edit its width through the
    ## inspector props form; the shared pipeline applies and reloads
    proc replaceField(h: var Harness; key, text: string) =
      h.click(key)
      h.frame(WidgetInput(pointer: h.pointer,
        keys: @[KeyEvent(kind: Home), KeyEvent(kind: End, shift: true),
                KeyEvent(kind: Text, text: text)]))
    ## keyboard: Down twice from Row picks Label, then Button
    ## (the Tree keeps the picked row inside its page)
    h.frame(WidgetInput(pointer: h.pointer,
      keys: @[KeyEvent(kind: Down)]))
    h.settle()
    h.frame(WidgetInput(pointer: h.pointer,
      keys: @[KeyEvent(kind: Down)]))
    h.settle()
    check h.m.selectedPath.value == @[0, 0, 1]
    check h.ui.gui.widgetBounds(
      widgetId("uisnap/treeprop/width")).isNone
    check h.ui.gui.widgetBounds(
      widgetId("uisnap/prop/width")).isSome
    h.replaceField("uisnap/prop/width", "222")
    nowNs += 500_000_000
    h.idleFrame()
    h.settle()
    check "222" in renderDoc(h.m.doc)
    var widthText = ""
    for row in h.st.propRows:
      if row.name == "width":
        widthText = row.value.value
    check "222" in widthText

  test "left split divider drags the finder/tree boundary":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    h.idleFrame()
    h.settle()
    let finderBefore =
      h.ui.gui.widgetBounds(widgetId("uisnap/finder-list")).get
    let treeBefore =
      h.ui.gui.widgetBounds(widgetId("uisnap/tree-list")).get
    let splitBefore = h.st.leftSplitPx
    check splitBefore > 0
    let c = h.center("uisnap/left-split/divider")
    h.pointer = c
    h.frame(WidgetInput(pointer: c, pressed: some(c), held: true))
    for i in 1 .. 6:
      let p = c + vec2(0, 80'f32 * i.float32 / 6'f32)
      h.pointer = p
      h.frame(WidgetInput(pointer: p, held: true))
    h.frame(WidgetInput(pointer: c + vec2(0, 80)))
    h.settle()
    check h.st.leftSplitPx == splitBefore + 80'f32
    let finderAfter =
      h.ui.gui.widgetBounds(widgetId("uisnap/finder-list")).get
    let treeAfter =
      h.ui.gui.widgetBounds(widgetId("uisnap/tree-list")).get
    check finderAfter.h - finderBefore.h in 78'f32 .. 82'f32
    check treeAfter.y - treeBefore.y in 78'f32 .. 82'f32
    check treeAfter.h < treeBefore.h

  test "dragging a Finder Button onto a Row inserts at the release point":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    let src = """
widget RootView() -> WidgetNode {.Region.}:
  Column([Row([Label("hi")]), Label("tail")], gap = 8'px)
"""
    openSource(h.m, h.st, src, "sample.nim")
    selectPath(h.m, h.st, @[0])
    h.idleFrame()
    h.settle()
    h.click("uisnap/tree/0")
    h.settle()
    h.st.gallerySearch := "button"
    h.idleFrame()
    h.settle()
    let target = h.center("uisnap/tree/0/0")
    let fromP = h.center("uisnap/finder-tree/pal/Button")
    h.pointer = fromP
    h.frame(WidgetInput(pointer: fromP, pressed: some(fromP), held: true))
    check h.st.drag.active
    let canvasPoint = h.center(canvasKey)
    h.frame(WidgetInput(pointer: canvasPoint, held: true))
    let preview = widgetId("uisnap/finder-drag")
    let first = h.ui.gui.layerPanel(preview)
    require first.isSome
    h.frame(WidgetInput(pointer: canvasPoint, held: true))
    let next = h.ui.gui.layerPanel(preview)
    require next.isSome
    check next.get.x > first.get.x
    # The release lands on the Row even though the last held event was over the canvas.
    h.pointer = target
    h.frame(WidgetInput(pointer: target, pointerReleased: some(target)), pollDrag = true)
    h.settle()
    check not h.st.drag.active
    check h.ui.gui.layerPanel(preview).isNone
    check h.m.selectedPath.value == @[0, 0, 1]
    check h.m.flatCalls.anyIt(it.name == "Button" and it.path == @[0, 0, 1])

  test "dragging an existing Button onto a Row reparents it":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    let src = """
widget RootView() -> WidgetNode {.Region.}:
  Column([Button(widgetId("existing"), "Move me"), Row([])])
"""
    openSource(h.m, h.st, src, "sample.nim")
    selectPath(h.m, h.st, @[0])
    h.idleFrame()
    h.settle()
    h.click("uisnap/tree/0")
    h.settle()
    let fromP = h.center("uisnap/tree/0/0")
    let target = h.center("uisnap/tree/0/1")
    h.pointer = fromP
    h.frame(WidgetInput(pointer: fromP, pressed: some(fromP), held: true))
    check h.st.widgetTreeDrag.active
    h.pointer = target
    h.frame(WidgetInput(pointer: target, held: true))
    check h.ui.gui.layerPanel(widgetId("uisnap/tree/drag-preview")).isSome
    h.frame(WidgetInput(pointer: target, pointerReleased: some(target)))
    h.settle()
    check h.m.selectedPath.value == @[0, 0, 0]
    check h.m.flatCalls.anyIt(it.name == "Row" and it.path == @[0, 0])
    check h.m.flatCalls.anyIt(it.name == "Button" and it.path == @[0, 0, 0])
    check not h.st.widgetTreeDrag.active

  test "dragging a tree row reorders siblings":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    let src = """
widget RootView() -> WidgetNode {.Region.}:
  Column([Row([Label("hi"), Button(widgetId("a/b"), "Go", width = 120)]),
    Label("tail")], gap = 8'px)
"""
    openSource(h.m, h.st, src, "sample.nim")
    selectPath(h.m, h.st, @[0])
    h.idleFrame()
    h.settle()
    h.click("uisnap/tree/0")
    h.settle()
    let fromP = h.center("uisnap/tree/0/1")
    let rowB = h.ui.gui.widgetBounds(widgetId("uisnap/tree/0/0")).get
    let toP = vec2(rowB.x + rowB.w * 0.5'f32, rowB.y + 2'f32)
    ## held throughout: press, travel, release edge (an idle
    ## held=false frame would read as a missed release)
    h.pointer = fromP
    h.frame(WidgetInput(pointer: fromP, pressed: some(fromP), held: true))
    h.pointer = toP
    h.frame(WidgetInput(pointer: toP, held: true))
    h.frame(WidgetInput(pointer: toP, held: true))
    h.frame(WidgetInput(pointer: toP, pointerReleased: some(toP)))
    h.settle()
    check h.m.selectedPath.value == @[0, 0]
    var at00, at01: string
    for fc in h.m.flatCalls:
      if fc.path == @[0, 0]:
        at00 = fc.name
      elif fc.path == @[0, 1]:
        at01 = fc.name
    check at00 == "Label"
    check at01 == "Row"
    let doc = renderDoc(h.m.doc)
    check doc.find("Label(\"tail\")") < doc.find("Row:")

  test "enum combos and padding fields edit container props":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    let src = """
widget RootView() -> WidgetNode {.Region.}:
  Row([Label("hi")], padding = Insets(left: 10'px, top: 4'pt),
    justify = SpaceBetween, align = AlignEnd, overflowX = OvClip)
"""
    openSource(h.m, h.st, src, "sample.nim")
    selectPath(h.m, h.st, @[0])
    h.idleFrame()
    h.settle()
    proc replaceField(h: var Harness; key, text: string) =
      h.click(key)
      h.frame(WidgetInput(pointer: h.pointer,
        keys: @[KeyEvent(kind: Home), KeyEvent(kind: End, shift: true),
                KeyEvent(kind: Text, text: text)]))
    proc flushEdits(h: var Harness) =
      nowNs += 500_000_000
      h.idleFrame()
      h.settle()
    proc rowValue(h: var Harness; name: string): string =
      for row in h.st.propRows:
        if row.name == name:
          return row.value.value
      ""
    check h.ui.gui.widgetBounds(widgetId("uisnap/prop/justify")).isSome
    check h.ui.gui.widgetBounds(
      widgetId("uisnap/prop/padding/top")).isSome
    check h.ui.gui.widgetBounds(widgetId("uisnap/prop/overflowX")).isSome
    check h.rowValue("padding") == "4 pt, 0, 0, 10"
    ## justify combo: pick "Space around" (index 4)
    h.click("uisnap/prop/justify")
    h.idleFrame()
    h.settle()
    h.click("uisnap/prop/justify/4")
    h.flushEdits()
    check h.rowValue("justify") == "SpaceAround"
    check "justify = SpaceAround" in renderDoc(h.m.doc)
    ## overflowX combo: pick "Auto" (index 4); its row is last in
    ## the props list, so scroll the inspector body until visible
    h.m.version := h.m.version.value + 1
    h.ui.gui.debug = true
    h.idleFrame()
    var inspArea: bumpy.Rect
    for flash in h.ui.gui.runtime.flashes:
      if flash.name == "InspectorBody":
        inspArea = flash.area
    h.ui.gui.debug = false
    require inspArea.w > 0 and inspArea.h > 0
    let inspPt = inspArea.xy + inspArea.wh * 0.5'f32
    h.pointer = inspPt
    for i in 0 ..< 10:
      let ob = h.ui.gui.widgetBounds(widgetId("uisnap/prop/overflowX"))
      if ob.isSome and ob.get.y >= inspArea.y and
          ob.get.y + ob.get.h <= inspArea.y + inspArea.h:
        break
      h.frame(WidgetInput(pointer: inspPt, wheel: vec2(0, -120)))
      h.idleFrame()
    h.settle()
    h.click("uisnap/prop/overflowX")
    h.idleFrame()
    h.settle()
    h.click("uisnap/prop/overflowX/4")
    h.flushEdits()
    check "overflowX = OvAuto" in renderDoc(h.m.doc)
    ## padding: rewrite the top side (keeping its pt unit), other
    ## sides survive
    h.replaceField("uisnap/prop/padding/top", "20")
    h.flushEdits()
    check "top: pt(20.0)" in renderDoc(h.m.doc)
    check h.rowValue("padding") == "20.0 pt, 0.0, 0.0, 10.0"

  test "inspector coalesces field input and applies after the last change":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    selectRoot(h.m, h.st, "Actions")
    h.idleFrame()
    h.settle()
    let before = renderDoc(h.m.doc)
    proc replaceField(h: var Harness; key, text: string) =
      h.click(key)
      h.frame(WidgetInput(pointer: h.pointer,
        keys: @[KeyEvent(kind: Home), KeyEvent(kind: End, shift: true),
                KeyEvent(kind: Text, text: text)]))
    h.replaceField("uisnap/prop/label", "Apply together")
    nowNs += 250_000_000
    h.replaceField("uisnap/prop/width", "222")
    nowNs += 200_000_000
    h.idleFrame()
    check renderDoc(h.m.doc) == before
    nowNs += 300_000_000
    h.idleFrame()
    check "Apply together" in renderDoc(h.m.doc)
    check "222" in renderDoc(h.m.doc)
    check h.ui.gui.widgetBounds(widgetId("uisnap/propapply/width")).isNone
    ## the length field never submits incorrect input: "bad" is a
    ## keystroke that cannot become an amount, so it is reverted in
    ## the field and the bound value (and doc) keep the last good px
    h.replaceField("uisnap/prop/width", "bad")
    h.replaceField("uisnap/prop/label", "Valid sibling")
    nowNs += 500_000_000
    h.idleFrame()
    check "Valid sibling" in renderDoc(h.m.doc)
    check "222" in renderDoc(h.m.doc)
    check "rejected" notin h.m.status
    for row in h.st.propRows:
      if row.name == "width":
        check row.value.value == "222.0"

  test "length field unit menu picks a common fraction from its submenu":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    selectRoot(h.m, h.st, "Actions")
    h.idleFrame()
    h.settle()
    proc widthRow(h: var Harness): string =
      for row in h.st.propRows:
        if row.name == "width":
          return row.value.value
      ""
    proc clickOnce(h: var Harness; key: string) =
      let point = h.center(key)
      h.pointer = point
      h.frame(WidgetInput(pointer: point, pressed: some(point),
        pointerReleased: some(point), held: true))
    check h.widthRow() == "120"
    check h.ui.gui.widgetBounds(
      widgetId("uisnap/prop/width/unit")).isSome
    ## incorrect keystrokes are reverted in the field, never bound
    h.click("uisnap/prop/width")
    h.frame(WidgetInput(pointer: h.pointer,
      keys: @[KeyEvent(kind: Home), KeyEvent(kind: End, shift: true),
              KeyEvent(kind: Text, text: "-9x")]))
    h.idleFrame()
    check h.widthRow() == "120"
    ## open the unit menu, hover the vw submenu, pick 1/2 vw (item 2)
    h.clickOnce("uisnap/prop/width/unit")
    h.idleFrame()
    h.settle()
    h.pointer = h.center("uisnap/prop/width/unit/4")
    h.idleFrame()
    h.idleFrame()
    check h.ui.gui.widgetBounds(
      widgetId("uisnap/prop/width/unit/4/2")).isSome
    h.clickOnce("uisnap/prop/width/unit/4/2")
    h.idleFrame()
    h.settle()
    check h.widthRow() == "1/2 vw"
    nowNs += 500_000_000
    h.idleFrame()
    h.settle()
    check "fraction(1, 2)" in renderDoc(h.m.doc)
    ## a plain unit pick keeps the amount: px -> "1/2" -> px(0.5);
    ## settling runs past the debounce, so the reloaded field text
    ## is the applied source amount
    h.clickOnce("uisnap/prop/width/unit")
    h.idleFrame()
    h.settle()
    h.clickOnce("uisnap/prop/width/unit/0")
    h.idleFrame()
    h.settle()
    check h.widthRow() == "0.5"
    check "px(0.5)" in renderDoc(h.m.doc)

  test "editing an event or source uses the same idle deadline":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    selectRoot(h.m, h.st, "Actions")
    h.idleFrame()
    h.settle()
    proc replaceField(h: var Harness; key, text: string) =
      let field = h.ui.gui.widgetBounds(widgetId(key)).get
      let point = field.xy + vec2(field.w / 2, 12)
      h.pointer = point
      h.frame(WidgetInput(pointer: point, pressed: some(point), held: true))
      h.idleFrame()
      require h.ui.gui.focusedId() == widgetId(key)
      var keys: seq[KeyEvent]
      for i in 0 ..< 12:
        keys.add KeyEvent(kind: Down)
      keys.add KeyEvent(kind: End)
      keys.add KeyEvent(kind: Home, shift: true)
      for i in 0 ..< 12:
        keys.add KeyEvent(kind: Up, shift: true)
      keys.add KeyEvent(kind: Text, text: text)
      h.frame(WidgetInput(pointer: h.pointer, keys: keys))
    h.click("uisnap/insp/1")
    h.settle()
    h.replaceField("uisnap/ev/Pressed", "echo 123")
    h.click("uisnap/insp/3")
    check "echo 123" notin renderDoc(h.m.doc)
    nowNs += 500_000_000
    h.idleFrame()
    check "echo 123" in renderDoc(h.m.doc)
    h.replaceField("uisnap/callsrc", "Label(\"New source\")")
    check "New source" notin renderDoc(h.m.doc)
    nowNs += 500_000_000
    h.idleFrame()
    check "New source" in renderDoc(h.m.doc)
    check h.m.selectedPath.value == @[0]
    h.click("uisnap/edit-root")
    h.settle()
    ## definition now opens as code-form; switch to raw source to
    ## exercise the raw definition debounce path
    h.click("uisnap/defraw")
    h.settle()
    let definition = """
widget Actions(g: int) -> WidgetNode {.Region.}:
  Label("New definition")
"""
    h.replaceField("uisnap/defsrc", definition)
    check h.st.defSource.value == definition
    check "New definition" notin renderDoc(h.m.doc)
    nowNs += 500_000_000
    h.idleFrame()
    check "New definition" in renderDoc(h.m.doc)
    check h.m.doc.tops[h.m.selectedTop.value].widgetName == "Actions"
    check h.m.selectedPath.value == @[0]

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
    require h.ui.gui.widgetBounds(widgetId("uisnap/finder-tree/pal/Button")).isSome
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
    ## categories start collapsed (content fits, nothing to scroll);
    ## expand them all so the list overflows, then scroll it
    for cat in widgetCategories():
      h.st.finderExpanded.add "category/" & cat
    h.st.finderExpanded.add "category/Project components"
    bump(h.m)
    h.idleFrame()
    h.settle()
    ## search stays pinned above the scroll area while scrolling,
    ## and the list really scrolls (content moves under the wheel)
    let searchY = h.ui.gui.widgetBounds(widgetId("uisnap/gsearch")).get.y
    h.pointer = h.center("uisnap/finder-tree/root")
    h.frame(WidgetInput(pointer: h.pointer, wheel: vec2(0, -300)))
    h.settle()
    check h.st.finderScroll.offset > 100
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

  test "clicking a finder item does not insert, dragging does":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    h.st.gallerySearch := "label"
    h.idleFrame()
    h.settle()
    let before = renderDoc(h.m.doc)
    ## plain click: press and release on the row inserts nothing
    h.click("uisnap/finder-tree/pal/Label")
    h.settle()
    check renderDoc(h.m.doc) == before
    check not h.st.drag.active
    ## a click the finder missed on release (poll-finalized) also
    ## inserts nothing
    h.st.drag = DragState(active: true, name: "Button",
      itemId: widgetId("uisnap/finder-tree/pal/Button"), fromX: 10,
      fromY: 10, x: 10, y: 10, wasHeld: true)
    pollRuntime(h.rt, h.m, h.st, h.ui, nil)
    check h.st.dragDropKind == dragNone
    h.idleFrame()
    h.settle()
    check renderDoc(h.m.doc) == before
    ## drag and drop onto the canvas inserts
    h.dragToCanvas("uisnap/finder-tree/pal/Label")
    check "Label(id = widgetId(\"uisnap/0-label\"))" in renderDoc(h.m.doc)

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
    h.st.gallerySearch := "button"
    h.idleFrame()
    h.settle()
    let before = renderDoc(h.m.doc)
    let fromP = h.center("uisnap/finder-tree/pal/Button")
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

  test "the inspector scrollbar is visible and moves with the form":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    h.st.propRows.setLen(0)
    for i in 0 ..< 50:
      h.st.propRows.add PropRow(name: "Property " & $i, kind: pkBool,
        onVal: watched(false))
    h.ui.gui.debug = true
    h.idleFrame()
    var area: bumpy.Rect
    for flash in h.ui.gui.runtime.flashes:
      if flash.name == "InspectorBody":
        area = flash.area
    require area.w > 0 and area.h > 0
    h.ui.gui.debug = false
    h.settle()
    let row = widgetId("uisnap/propbool/Property 0")
    let firstRow = h.ui.gui.widgetBounds(row).get
    let pixel = int(area.y + 10) * int(h.canvas.size.x) + int(area.x + area.w - 4)
    let before = h.artist.readPixels(h.canvas)[pixel]
    h.pointer = area.xy + area.wh * 0.5'f32
    h.frame(WidgetInput(pointer: h.pointer, wheel: vec2(0, -20)))
    check h.ui.gui.widgetBounds(row).get.y < firstRow.y
    h.settle()
    check h.artist.readPixels(h.canvas)[pixel] != before

  test "the finder and problems scrollbar thumbs repaint on wheel input":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    for i in 0 ..< 50:
      h.m.errors.add "Problem " & $i
    h.ui.gui.debug = true
    h.idleFrame()
    var problemsArea: bumpy.Rect
    for flash in h.ui.gui.runtime.flashes:
      if flash.name == "ProblemsPane":
        problemsArea = flash.area
    require problemsArea.w > 0
    h.ui.gui.debug = false
    h.settle()
    ## categories start collapsed; expand them all so the finder
    ## overflows and its scrollbar thumb can move
    for cat in widgetCategories():
      h.st.finderExpanded.add "category/" & cat
    h.st.finderExpanded.add "category/Project components"
    bump(h.m)
    h.idleFrame()
    h.settle()
    let finderTrack = h.ui.gui.widgetBounds(widgetId("uisnap/finder-tree/scrollbar"))
    require finderTrack.isSome
    for (pane, area) in [("Finder", finderTrack.get), ("Problems", problemsArea)]:
      checkpoint pane & ": " & $area
      let x = int(area.x + area.w - (if pane == "Problems": 8 else: 4))
      let y = int(area.y + 10)
      let pixelIndex = y * int(h.canvas.size.x) + x
      let initial = h.artist.readPixels(h.canvas)[pixelIndex]
      h.pointer = area.xy + area.wh * 0.5'f32
      h.frame(WidgetInput(pointer: h.pointer, wheel: vec2(0, -300)))
      h.settle()
      check h.artist.readPixels(h.canvas)[pixelIndex] != initial
      if pane == "Finder":
        ## (checked after settle above; glyphs must also clip during
        ## the spring: sample the pane padding band below the canvas
        ## right after a wheel frame, mid-animation)
        let canvasB = h.ui.gui.widgetBounds(
          widgetId("uisnap/finder-list")).get
        let bandY = int(canvasB.y + canvasB.h + 3)
        let bandX0 = int(canvasB.x + 4)
        let bandX1 = int(canvasB.x + canvasB.w - 4)
        let bandXs = [bandX0, (bandX0 + bandX1) div 2, bandX1]
        let beforePx = h.artist.readPixels(h.canvas)
        let bandBefore = @[beforePx[bandY * int(h.canvas.size.x) + bandXs[0]],
          beforePx[bandY * int(h.canvas.size.x) + bandXs[1]],
          beforePx[bandY * int(h.canvas.size.x) + bandXs[2]]]
        h.pointer = area.xy + area.wh * 0.5'f32
        h.frame(WidgetInput(pointer: h.pointer, wheel: vec2(0, 300)))
        h.frame(WidgetInput(pointer: h.pointer))
        let pixels2 = h.artist.readPixels(h.canvas)
        for i, x in bandXs:
          check pixels2[bandY * int(h.canvas.size.x) + x] == bandBefore[i]
        ## scrolled rows stay inside the finder canvas clip: layout
        ## bounds may extend past the bottom during rubber-band pull
        ## (paint is clipped there, checked via the band above), but
        ## never past the sides or above the canvas top
        let canvas = h.ui.gui.widgetBounds(
          widgetId("uisnap/finder-list")).get
        for rowId in ["root", "category/display", "category/layout",
                      "pal/Label", "pal/Button", "pal/Row", "pal/Column"]:
          let b = h.ui.gui.widgetBounds(
            widgetId("uisnap/finder-tree/" & rowId))
          if b.isSome:
            check b.get.x >= canvas.x and b.get.y >= canvas.y - 0.5'f32 and
              b.get.x + b.get.w <= canvas.x + canvas.w + 0.5'f32

  test "poll finalizes a drag drop the finder missed":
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
      itemId: widgetId("uisnap/finder-tree/pal/Button"), fromX: 10, fromY: 10,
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

  test "toolbar File and Help menus open rows and help dialogs":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    h.idleFrame()
    h.settle()
    ## icon-only menu titles: square boxes, no title text width
    check abs(h.ui.gui.widgetBounds(
      widgetId("uisnap/menu/file")).get.w - 28'f32) < 0.5'f32
    check abs(h.ui.gui.widgetBounds(
      widgetId("uisnap/menu/help")).get.w - 28'f32) < 0.5'f32
    ## File menu: New/Open/Save rows and Reset Layout exist once open
    h.click("uisnap/menu/file")
    h.settle()
    for i in 0 ..< 12:
      h.idleFrame()
    h.settle()
    for row in ["0", "1", "2", "3", "5", "7"]:
      doAssert h.ui.gui.widgetBounds(
        widgetId("uisnap/menu/file/" & row)).isSome, "file row " & row
    h.click("uisnap/menu/file/7")
    h.settle()
    check h.st.showNewForm.value == false
    check h.st.helpKind.value == 0
    ## Help menu: About opens its dialog, OK closes it
    h.click("uisnap/menu/help")
    h.settle()
    for i in 0 ..< 12:
      h.idleFrame()
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/menu/help/0")).isSome
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/menu/help/1")).isSome
    h.click("uisnap/menu/help/1")
    h.settle()
    check h.st.helpKind.value == 2
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/help-ok")).isSome
    h.click("uisnap/help-ok")
    h.settle()
    check h.st.helpKind.value == 0
    var guard = 0
    while h.st.helpDialogShown and guard < 240:
      h.idleFrame()
      inc guard
    h.settle()
    ## Keyboard Shortcuts opens its dialog, Escape dismisses it
    h.pickToolbarMenuItem("uisnap/menu/help", "0")
    check h.st.helpKind.value == 1
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/help-ok")).isSome
    h.frame(WidgetInput(pointer: h.pointer,
      keys: @[KeyEvent(kind: Escape)]))
    h.settle()
    check h.st.helpKind.value == 0

  test "toolbar View menu restores an undocked pane":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    h.idleFrame()
    h.settle()
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/menu/view")).isSome
    ## undock the inspector pane, then restore it through
    ## View > Not docked > Inspector (floating)
    h.click("uisnap-dock/undock/inspector")
    h.settle()
    check h.ui.dockSnapshot("uisnap-dock").panes["inspector"].float
    h.click("uisnap/menu/view")
    h.settle()
    for i in 0 ..< 12:
      h.idleFrame()
    h.settle()
    h.pointer = h.center("uisnap/menu/view/2") ## "Not docked" row
    h.idleFrame()
    h.idleFrame()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/menu/view/2/0")).isSome
    h.click("uisnap/menu/view/2/0")
    h.settle()
    check not h.ui.dockSnapshot("uisnap-dock").panes["inspector"].float

  test "glyph field picks from grid and by name":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    openSource(h.m, h.st, """
widget RootView() -> WidgetNode {.Region.}:
  Row([IconButton(widgetId("a/icon"), iconStar)])
""", "sample.nim")
    selectPath(h.m, h.st, @[0, 0])
    h.idleFrame()
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/prop/glyph/name")).isSome
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/prop/glyph/toggle")).isSome
    ## open the popover: search on top, grid filtered by current name
    h.click("uisnap/prop/glyph/toggle")
    h.settle()
    for i in 0 ..< 12:
      h.idleFrame()
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/prop/glyph/search")).isSome
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/prop/glyph/g/star-half")).isSome
    ## search filters the grid
    h.click("uisnap/prop/glyph/search")
    h.frame(WidgetInput(pointer: h.pointer,
      keys: @[KeyEvent(kind: Home), KeyEvent(kind: End, shift: true),
              KeyEvent(kind: Text, text: "save")]))
    h.settle()
    for i in 0 ..< 12:
      h.idleFrame()
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/prop/glyph/g/save")).isSome
    check h.ui.gui.widgetBounds(
      widgetId("uisnap/prop/glyph/g/star-half")).isNone
    ## widen the search and wheel to the last glyph (grid is windowed)
    h.click("uisnap/prop/glyph/search")
    h.frame(WidgetInput(pointer: h.pointer,
      keys: @[KeyEvent(kind: Home), KeyEvent(kind: End, shift: true),
              KeyEvent(kind: Text, text: "a")]))
    h.settle()
    for i in 0 ..< 12:
      h.idleFrame()
    h.settle()
    check h.ui.gui.widgetBounds(
      widgetId("uisnap/prop/glyph/g/zap")).isNone
    let wheelPt = h.center("uisnap/prop/glyph/search")
    h.pointer = wheelPt
    let grid = h.ui.gui.widgetBounds(widgetId("uisnap/prop/glyph/grid")).get
    h.frame(WidgetInput(pointer: wheelPt, wheel: vec2(0, 1)))
    require h.st.glyphScroll.shownOffset < 0
    check h.st.glyphScroll.offset == 0
    h.settle()
    check h.st.glyphScroll.shownOffset == 0
    h.frame(WidgetInput(pointer: wheelPt, wheel: vec2(0, -1)))
    check h.st.glyphScroll.shownOffset > 0
    check h.st.glyphScroll.shownOffset < 48
    var firstGlyph: WidgetId
    for glyph in allIcons:
      if "a" in glyph.name:
        firstGlyph = widgetId("uisnap/prop/glyph/g/" & glyph.name)
        break
    let cell = h.ui.gui.widgetBounds(firstGlyph).get
    check cell.y < grid.y and cell.h == 36
    check h.ui.gui.runtime.layout.occluded(firstGlyph, cell.x + 1, cell.y + 1)
    h.frame(WidgetInput(pointer: wheelPt, wheel: vec2(0, -300)))
    h.settle()
    for i in 0 ..< 12:
      h.idleFrame()
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/prop/glyph/g/zap")).isSome
    h.click("uisnap/prop/glyph/g/zap")
    h.settle()
    check currentPopup() == WidgetId()
    nowNs += 500_000_000
    h.idleFrame()
    h.settle()
    check "iconZap" in renderDoc(h.m.doc)
    ## typing a valid kebab name in the name field writes the ident
    h.click("uisnap/prop/glyph/name")
    h.frame(WidgetInput(pointer: h.pointer,
      keys: @[KeyEvent(kind: Home), KeyEvent(kind: End, shift: true),
              KeyEvent(kind: Text, text: "save")]))
    h.settle()
    nowNs += 500_000_000
    h.idleFrame()
    h.settle()
    check "iconSave" in renderDoc(h.m.doc)
    check "iconZap" notin renderDoc(h.m.doc)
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
    h.pickToolbarMenuItem("uisnap/menu/file", "1")
    check h.st.projDialogTab.value == 1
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

  test "scratch canvas builds before choosing a destination and saves the full project":
    var h = startHarness()
    let parent = createTempDir("uisnap-save-test-", "")
    defer:
      stopRuntime(h.rt)
      h.artist.close()
      sdl3.quit()
      removeDir(parent)
    let destination = parent / "saved-scratch"
    openScratchProject(h.m, h.st, h.rt)
    require h.rt.supervisor != nil
    let previewRoot = h.rt.previewRoot
    let previewBuild = h.rt.previewBuild
    check h.m.isScratch
    check h.m.selectedPath.value == @[0]
    check h.m.files.len == 4 ## entry, state, customWidgets, views
    check h.m.errors.len == 0
    h.idleFrame()
    h.settle()
    doAssert h.waitForPreview(), "scratch preview " & $h.rt.supervisor.state &
      ": " & h.rt.supervisor.output
    let previewPid = h.rt.supervisor.server.processID()
    let previewConnection = h.rt.lastReconnectTicks
    let previewFrame = h.rt.session.frameSeq()
    nowNs = getMonoTime().ticks
    h.ui.gui.runtime.clock.source = proc(): int64 = nowNs
    h.st.gallerySearch := "button"
    h.idleFrame()
    h.settle()
    let fromP = h.center("uisnap/finder-tree/pal/Button")
    let toP = h.center(canvasKey)
    h.frame(WidgetInput(pointer: fromP, pressed: some(fromP), held: true))
    h.frame(WidgetInput(pointer: toP, held: true))
    h.frame(WidgetInput(pointer: toP))
    check "Button" in renderDoc(h.m.doc)
    check h.m.dirty
    check not dirExists(destination)
    h.idleFrame()
    h.settle()
    h.click("uisnap/prop/label")
    h.frame(WidgetInput(pointer: h.pointer,
      keys: @[KeyEvent(kind: Home), KeyEvent(kind: End, shift: true),
              KeyEvent(kind: Text, text: "Updated button")]))
    check "label = \"Updated button\"" notin renderDoc(h.m.doc)
    check h.ui.gui.nextWake().isSome
    nowNs += 500_000_000
    h.idleFrame()
    require "label = \"Updated button\"" in renderDoc(h.m.doc)
    require readFile(previewRoot / "src/scratch/views.nim") ==
      renderDocPreview(h.m.doc, h.m.previewWidget.value, h.m.knownWidgets)
    doAssert h.waitForPreview(previewPid, previewConnection, previewFrame),
      $h.rt.supervisor.state & " / " & h.rt.supervisor.output

    nowNs = getMonoTime().ticks
    h.ui.gui.runtime.clock.source = proc(): int64 = nowNs
    h.click("uisnap/save")
    h.settle()
    check h.st.savingProject.value
    check h.st.showNewForm.value
    h.st.savePath := parent
    h.idleFrame()
    h.settle()
    h.click("uisnap/saveproj")
    check h.m.isScratch
    check h.m.dirty
    check "already exists" in h.m.status
    let selection = h.m.selectedPath.value
    h.st.savePath := destination
    h.idleFrame()
    h.settle()
    h.click("uisnap/saveproj")
    check not h.st.showNewForm.value
    check not h.m.isScratch
    check not h.m.dirty
    check h.m.selectedPath.value == selection
    check not dirExists(previewRoot)
    check not dirExists(previewBuild)
    check detectProject(destination).ok
    check fileExists(destination / "src/scratch.nim")
    require fileExists(destination / "src/scratch/state.nim")
    check readFile(destination / "src/scratch/views.nim") == renderDoc(h.m.doc)
    doAssert h.waitForPreview(), h.rt.supervisor.output

  test "new/open dialog creates a project whose inserted containers compile":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    h.idleFrame()
    h.settle()
    h.pickToolbarMenuItem("uisnap/menu/file", "0")
    check h.st.projDialogTab.value == 0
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
    let parent = createTempDir("uisnap-dialog-test-", "")
    defer: removeDir(parent)
    let ellipseRoot = currentSourcePath.parentDir.parentDir.parentDir.parentDir
    createSymlink(ellipseRoot, parent / "ellipse")
    for dep in ["nifkit", "niftree", "plugnim"]:
      let checkout = ellipseRoot.parentDir / dep
      if dirExists(checkout / "src"):
        createSymlink(checkout, parent / dep)
    h.st.newName := "dialogapp"
    h.st.newParent := parent
    h.idleFrame()
    h.settle()
    h.click("uisnap/createproj")
    h.settle()
    check h.m.projectName == "dialogapp"
    check not h.st.showNewForm.value
    defer: stopRuntime(h.rt)
    doAssert h.waitForPreview(), h.rt.supervisor.output
    let session = h.rt.session
    let firstPid = h.rt.supervisor.server.processID()
    let firstConnection = h.rt.lastReconnectTicks
    let firstFrame = session.frameSeq()
    h.st.gallerySearch := "row"
    h.idleFrame()
    h.settle()
    h.dragToCanvas("uisnap/finder-tree/pal/Row")
    check h.m.selectedPath.value == @[0, 1]
    doAssert h.waitForPreview(firstPid, firstConnection, firstFrame), h.rt.supervisor.output
    check h.rt.session == session
    check h.rt.session.frameSeq() > firstFrame
    let appDir = parent / "dialogapp"
    let viewsPath = appDir / "src/dialogapp/views.nim"
    check "uisnap/1-row" in readFile(viewsPath)

    let secondPid = h.rt.supervisor.server.processID()
    let secondConnection = h.rt.lastReconnectTicks
    let secondFrame = session.frameSeq()
    h.st.gallerySearch := "column"
    h.idleFrame()
    h.settle()
    h.dragToCanvas("uisnap/finder-tree/pal/Column")
    check h.m.selectedPath.value == @[0, 1, 0]
    check "uisnap/2-column" in readFile(viewsPath)
    doAssert h.waitForPreview(secondPid, secondConnection, secondFrame), h.rt.supervisor.output

    # Leave the empty Column unselected. Its right edge is inside the Row,
    # so an outline there must belong to the Column itself.
    proc edgeIsClear(): bool =
      let pixels = session.canvasPixels()
      let edge = (67 * session.canvasW + 43) * 4
      let background = (67 * session.canvasW + 45) * 4
      pixels[edge .. edge + 3] == pixels[background .. background + 3]
    var beforeFrame = session.frameSeq()
    selectPath(h.m, h.st, @[0])
    sendMapAndSelection(h.rt, h.m)
    doAssert h.waitForPreview(previousFrame = beforeFrame, matches = edgeIsClear)
    beforeFrame = session.frameSeq()
    h.pointer = h.ui.gui.widgetBounds(widgetId(canvasKey)).get.xy + vec2(31, 67)
    h.idleFrame()
    doAssert h.waitForPreview(previousFrame = beforeFrame,
      matches = proc(): bool = not edgeIsClear())
    beforeFrame = session.frameSeq()
    h.pointer = h.center("uisnap/finder-tree/pal/Column")
    h.idleFrame()
    doAssert h.waitForPreview(previousFrame = beforeFrame, matches = edgeIsClear)

    selectPath(h.m, h.st, @[0, 1, 0])
    let thirdPid = h.rt.supervisor.server.processID()
    let thirdConnection = h.rt.lastReconnectTicks
    let thirdFrame = session.frameSeq()
    let thirdImage = hash(session.canvasPixels())
    h.st.gallerySearch := "button"
    h.idleFrame()
    h.settle()
    h.dragToCanvas("uisnap/finder-tree/pal/Button")
    check h.m.selectedPath.value == @[0, 1, 0, 0]
    check "Button" in readFile(viewsPath)
    doAssert h.waitForPreview(thirdPid, thirdConnection, thirdFrame), h.rt.supervisor.output
    check h.rt.session == session
    check h.rt.session.frameSeq() > thirdFrame
    check hash(session.canvasPixels()) != thirdImage
    ## reopen and cancel via the footer button
    h.pickToolbarMenuItem("uisnap/menu/file", "0")
    check h.st.showNewForm.value
    h.click("uisnap/projcancel")
    h.settle()
    check not h.st.showNewForm.value
  test "code-form renders definition and opens inline editors":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    h.st.defName = "Header"
    loadCallFields(h.m, h.st)
    h.st.inspTab := 3
    h.idleFrame()
    h.settle()
    ## Header definition as code-form: "(" span and panel exist
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/codeform/head0/2")).isSome
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/codeform/panel")).isSome
    ## click "(" -> inline param editor
    h.click("uisnap/codeform/head0/2")
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/codeform/pname/t")).isSome
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/codeform/padd")).isSome
    ## close params again so the layout is short, then click the
    ## first body insertion line (lower lines sit below the
    ## inspector scroll viewport while an editor above is open)
    h.click("uisnap/codeform/head0/2")
    h.settle()
    h.pointer = h.center("uisnap/codeform/insprobe0")
    h.idleFrame()
    h.idleFrame()
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/codeform/ins0/0")).isSome
    h.click("uisnap/codeform/ins0/0")
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/codeform/ins/emits")).isSome
    h.click("uisnap/codeform/ins/emits")
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/codeform/insname")).isSome
    ## click return type -> return/pragma editor (wraps to line 1)
    h.click("uisnap/codeform/head1/1")
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/codeform/retopt/bool")).isSome
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/codeform/featlist/Focusable")).isSome
    ## paint proof: the frame has real content, not a blank panel
    h.ui.gui.damageAll()
    h.idleFrame()
    let pixels = h.artist.readPixels(h.canvas)
    var raw = newString(pixels.len * 4)
    for i, p in pixels:
      raw[i * 4] = char(p.r)
      raw[i * 4 + 1] = char(p.g)
      raw[i * 4 + 2] = char(p.b)
      raw[i * 4 + 3] = char(p.a)
    writeFile("/tmp/opencode/uisnap-codeform.rgba", raw)
    var seen: HashSet[ColorRGBX]
    for p in pixels:
      seen.incl p
    check seen.len > 8
  test "finder new-widget button opens dialog and creates widget":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    h.idleFrame()
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/newwidget")).isSome
    h.click("uisnap/newwidget")
    h.settle()
    check h.st.showWidgetForm.value
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/new-widget-name")).isSome
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/newwidget-create")).isSome
    h.st.newWidgetName := "FancyCard"
    h.idleFrame()
    h.settle()
    h.click("uisnap/newwidget-create")
    h.settle()
    check not h.st.showWidgetForm.value
    check "widget FancyCard" in renderDoc(h.m.doc)
    check "FancyCard" in h.m.projectWidgets
    ## creation lands in the Source tab code-form for the new def
    check h.st.inspTab.value == 3
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/codeform/head0/2")).isSome

  test "new widget dialog creates a widget through the form":
    var h = startHarness()
    defer:
      stopRuntime(h.rt)
      h.artist.close()
      sdl3.quit()
    proc replaceField(h: var Harness; key, text: string) =
      h.click(key)
      h.frame(WidgetInput(pointer: h.pointer,
        keys: @[KeyEvent(kind: Home), KeyEvent(kind: End, shift: true),
                KeyEvent(kind: Text, text: text)]))
    proc panelH(h: var Harness): float32 =
      let panel = h.ui.gui.layerPanel(
        widgetId("uisnap/widget-form-dialog"))
      if panel.isSome: panel.get.h else: -1'f32
    var tabHeights: seq[float32]
    h.idleFrame()
    h.settle()
    h.pickToolbarMenuItem("uisnap/menu/file", "2") ## New Widget...
    check h.st.showWidgetForm.value
    check h.st.wfEditing == ""
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/wf-name")).isSome
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/wf-confirm")).isSome
    check h.inView("uisnap/wf-name")
    ## paint proof: force a full repaint with the dialog open and
    ## dump the frame (inspected visually during development)
    h.ui.gui.damageAll()
    h.idleFrame()
    h.settle()
    let dlgPixels = h.artist.readPixels(h.canvas)
    var dlgRaw = newString(dlgPixels.len * 4)
    for i, p in dlgPixels:
      dlgRaw[i * 4] = char(p.r)
      dlgRaw[i * 4 + 1] = char(p.g)
      dlgRaw[i * 4 + 2] = char(p.b)
      dlgRaw[i * 4 + 3] = char(p.a)
    writeFile("/tmp/opencode/uisnap-widget-dialog.rgba", dlgRaw)
    var dlgNonBg = 0
    for p in dlgPixels:
      if p != dlgPixels[0]:
        inc dlgNonBg
    check dlgNonBg > 10000
    tabHeights.add h.panelH()
    ## enum fields are comboboxes, not free text
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/wf-category")).isSome
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/wf-return")).isSome
    ## Params tab paints its rows
    h.click("uisnap/wf-tab/1")
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/wf-param-name/0")).isSome
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/wf-param-add")).isSome
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/wf-param-typecombo/0")).isSome
    tabHeights.add h.panelH()
    ## Events tab paints emits and handler rows
    h.click("uisnap/wf-tab/2")
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/wf-emit-add")).isSome
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/wf-handler-add")).isSome
    h.click("uisnap/wf-emit-add")
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/wf-emit-name/0")).isSome
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/wf-emit-namecombo/0")).isSome
    h.click("uisnap/wf-emit-field-add/0")
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/wf-emit-field-name/0/0")).isSome
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/wf-emit-field-typecombo/0/0")).isSome
    h.click("uisnap/wf-handler-add")
    h.settle()
    doAssert h.ui.gui.widgetBounds(
      widgetId("uisnap/wf-handler-namecombo/0")).isSome
    h.ui.gui.damageAll()
    h.idleFrame()
    h.settle()
    let evPixels = h.artist.readPixels(h.canvas)
    var evRaw = newString(evPixels.len * 4)
    for i, p in evPixels:
      evRaw[i * 4] = char(p.r)
      evRaw[i * 4 + 1] = char(p.g)
      evRaw[i * 4 + 2] = char(p.b)
      evRaw[i * 4 + 3] = char(p.a)
    writeFile("/tmp/opencode/uisnap-widget-events.rgba", evRaw)
    tabHeights.add h.panelH()
    ## Body & code tab paints the multiline fields
    h.click("uisnap/wf-tab/3")
    h.settle()
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/wf-body")).isSome
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/wf-above")).isSome
    doAssert h.ui.gui.widgetBounds(widgetId("uisnap/wf-below")).isSome
    tabHeights.add h.panelH()
    ## back to the Widget tab, name the widget, create it
    h.click("uisnap/wf-tab/0")
    h.settle()
    tabHeights.add h.panelH()
    ## the dialog is the same height on every tab
    check tabHeights.len == 5
    var loH = tabHeights[0]
    var hiH = tabHeights[0]
    for ht in tabHeights:
      loH = min(loH, ht)
      hiH = max(hiH, ht)
    check loH > 0'f32
    check hiH - loH < 2'f32
    h.click("uisnap/wf-feat-focusable")
    h.settle()
    check h.st.wfFocusable.value
    h.replaceField("uisnap/wf-name", "RenderCard")
    h.settle()
    check h.st.wfName.value == "RenderCard"
    h.click("uisnap/wf-confirm")
    h.settle()
    var guard = 0
    while h.st.wfShown and guard < 240:
      h.idleFrame()
      inc guard
    check not h.st.showWidgetForm.value
    check "RenderCard" in h.m.projectWidgets
    var foundPath = ""
    var cardSrc = ""
    var consSrc = ""
    var sampleSrc = ""
    for f in h.m.files:
      if f.path.endsWith("renderCard.nim"):
        foundPath = f.path
        cardSrc = renderDoc(f.doc)
      if f.path.endsWith("customWidgets.nim"):
        consSrc = renderDoc(f.doc)
      if f.path.endsWith("sample.nim"):
        sampleSrc = renderDoc(f.doc)
    check foundPath == "renderCard.nim"
    check "Focusable" in cardSrc
    ## creating did not switch the editor onto the new widget
    check h.m.files[h.m.activeFile].path.endsWith("sample.nim")
    check "import ./renderCard" in consSrc
    check "export renderCard" in consSrc
    check "import ./customWidgets" in sampleSrc
    ## reopen in edit mode via the File menu, then cancel
    selectRoot(h.m, h.st, "RenderCard")
    h.pickToolbarMenuItem("uisnap/menu/file", "3") ## Edit Widget...
    check h.st.showWidgetForm.value
    check h.st.wfEditing == "RenderCard"
    check h.st.wfName.value == "RenderCard"
    h.click("uisnap/wf-cancel")
    h.settle()
    check not h.st.showWidgetForm.value

  test "canvas widget follows root selection":
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    check h.m.previewWidget.value == "Header"
    selectRoot(h.m, h.st, "Actions")
    h.idleFrame()
    h.settle()
    check h.m.previewWidget.value == "Actions"
    check h.m.previewDirty
  test "optimistic canvas paints inserted Button before the build":
    var h = startHarness()
    let root = createTempDir("uisnap-opt-render-", "", "/tmp/opencode")
    h.rt.previewRoot = root
    h.rt.supervisor = newHotloadSupervisor(root, "src/main.nim",
      root / "bin" / ".hotload.sock")
    h.rt.defsHashReal = defsHash(h.m)
    defer:
      try:
        stopRuntime(h.rt)
      except CatchableError:
        discard
      try:
        removeDir(root)
      except OSError:
        discard
      h.artist.close()
      sdl3.quit()
    let src = """
widget RootView() -> WidgetNode {.Region.}:
  Column([Label("hi")], gap = 8'px)
"""
    openSource(h.m, h.st, src, "sample.nim")
    selectPath(h.m, h.st, @[0])
    h.idleFrame()
    h.settle()
    ## prime the built-generation fingerprint after the open settle
    h.rt.defsHashReal = defsHash(h.m)
    h.rt.optimistic = false
    selectPath(h.m, h.st, @[0])
    insertChild(h.m, h.st, "Button")
    let insertedPath = h.m.selectedPath.value
    let buttonId = widgetId("uisnap/" & $(0) & "-button")
    ## poll+build in the same frame the real app would: the edit
    ## mirrors to the preview copy, optimistic activates, and the
    ## local tree paints without any server frame (session is nil)
    h.frame(WidgetInput(pointer: h.pointer), pollDrag = true)
    check h.rt.optimistic
    check h.rt.optStage == osPending
    check h.rt.session == nil
    h.idleFrame()
    h.settle()
    let bounds = h.ui.gui.widgetBounds(buttonId)
    check bounds.isSome
    if bounds.isSome:
      check bounds.get.x >= 0 and bounds.get.y >= 0 and
        bounds.get.w > 20 and bounds.get.h > 10
    ## click-to-select resolves locally against the optimistic tree
    selectPath(h.m, h.st, @[0])
    check h.m.selectedPath.value == @[0]
    h.click("uisnap/" & $(0) & "-button")
    h.settle()
    check h.m.selectedPath.value == insertedPath
  test "optimistic layout matches the direct (real) build exactly":
    ## parity proof: the same doc tree rendered through the
    ## optimistic interpreter and through a direct build identical
    ## to what the generated preview app compiles (seq-form
    ## Column/Row + real widget procs, rooted at the canvas rect
    ## like the server root placement) must place every widget at
    ## the same rect. Auto-width buttons stretch to the column
    ## width in both; explicit widths stay put in both.
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    let src = """
widget RootView() -> WidgetNode {.Region.}:
  Column([Button(widgetId("p/b1"), "Go"), Label("hi"),
    Row([Button(widgetId("p/b2"), "Two", width = 120),
      Button(widgetId("p/b3"), "Three")], gap = 8'px)],
    gap = 8'px, padding = 12'px)
"""
    openSource(h.m, h.st, src, "sample.nim")
    h.idleFrame()
    h.settle()
    ## optimistic pass: same activation the poll path sets
    h.rt.optimistic = true
    h.rt.stageRev := h.rt.stageRev.value + 1
    bump(h.m)
    h.idleFrame()
    h.settle()
    let canvasB = h.ui.gui.widgetBounds(widgetId(canvasKey))
    doAssert canvasB.isSome
    var optBounds: Table[string, bumpy.Rect]
    for id in ["p/b1", "p/b2", "p/b3"]:
      let b = h.ui.gui.widgetBounds(widgetId(id))
      doAssert b.isSome, id
      optBounds[id] = b.get
    ## labels select in the optimistic canvas under the shared
    ## map id (the Label box carries displayId via its id param)
    check h.ui.gui.widgetBounds(
      widgetId("uisnap-opt/0/1/label")).isSome
    h.click("uisnap-opt/0/1/label")
    h.settle()
    check h.m.selectedPath.value == @[0, 1]
    ## direct pass at the same root rect the server would use
    proc directFrame(h: var Harness) =
      nowNs += 16_666_667
      h.ui.beginWidgets(h.view, h.view, WidgetInput(pointer: h.pointer))
      let tree = h.ui.build:
        Column([Button(widgetId("p/b1"), "Go"), Label("hi"),
          Row([Button(widgetId("p/b2"), "Two", width = 120),
            Button(widgetId("p/b3"), "Three")], gap = 8'px)],
          gap = 8'px, padding = 12'px)
      h.ui.gui.resolveOnly(tree)
    let savedView = h.view
    h.view = canvasB.get
    for i in 0 ..< 4:
      directFrame(h)
    h.view = savedView
    for id in ["p/b1", "p/b2", "p/b3"]:
      let b = h.ui.gui.widgetBounds(widgetId(id))
      doAssert b.isSome, id
      check optBounds[id] == b.get

  test "optimistic multi-statement body matches generated semantics":
    ## generated widget bodies return their last statement (earlier
    ## ones build and discard); optimistic must place the same
    ## last kid at the canvas root, full-width like the server
    var h = startHarness()
    defer:
      h.artist.close()
      sdl3.quit()
    let src = """
widget RootView() -> WidgetNode {.Region.}:
  Label("hi")
  Column([Button(widgetId("p/m1"), "Go")], gap = 8'px, padding = 12'px)
"""
    openSource(h.m, h.st, src, "sample.nim")
    h.idleFrame()
    h.settle()
    h.rt.optimistic = true
    h.rt.stageRev := h.rt.stageRev.value + 1
    bump(h.m)
    h.idleFrame()
    h.settle()
    let canvasB = h.ui.gui.widgetBounds(widgetId(canvasKey))
    doAssert canvasB.isSome
    let optB = h.ui.gui.widgetBounds(widgetId("p/m1"))
    doAssert optB.isSome
    proc directFrame2(h: var Harness) =
      nowNs += 16_666_667
      h.ui.beginWidgets(h.view, h.view, WidgetInput(pointer: h.pointer))
      let tree = h.ui.build:
        Column([Button(widgetId("p/m1"), "Go")], gap = 8'px,
          padding = 12'px)
      h.ui.gui.resolveOnly(tree)
    let savedView2 = h.view
    h.view = canvasB.get
    for i in 0 ..< 4:
      directFrame2(h)
    h.view = savedView2
    let dirB = h.ui.gui.widgetBounds(widgetId("p/m1"))
    doAssert dirB.isSome
    check optB.get == dirB.get

  test "optimistic paints over live session during rebuild":
    var h = startHarness()
    let parent = createTempDir("uisnap-opt-live-", "")
    defer:
      stopRuntime(h.rt)
      h.artist.close()
      sdl3.quit()
      removeDir(parent)
    openScratchProject(h.m, h.st, h.rt)
    require h.rt.supervisor != nil
    h.idleFrame()
    h.settle()
    doAssert h.waitForPreview(), "scratch preview " & $h.rt.supervisor.state
    let frameBefore = h.rt.session.frameSeq()
    nowNs = getMonoTime().ticks
    h.ui.gui.runtime.clock.source = proc(): int64 = nowNs
    h.st.gallerySearch := "button"
    h.idleFrame()
    h.settle()
    let fromP = h.center("uisnap/finder-tree/pal/Button")
    let toP = h.center(canvasKey)
    h.frame(WidgetInput(pointer: fromP, pressed: some(fromP), held: true))
    h.frame(WidgetInput(pointer: toP, held: true))
    h.frame(WidgetInput(pointer: toP))
    check "Button" in renderDoc(h.m.doc)
    ## drive poll+build frames like the real update hook and probe
    ## the canvas while the rebuild is still pending: the inserted
    ## Button must be laid out AND painted locally (regression: kids
    ## built in the pane region registered bounds but their paints
    ## were dropped, flashing a blank canvas until the real frame)
    let (okw, w) = selectedWidget(h.m)
    require okw
    let (eok, el) = elemAtSafe(w, h.m.selectedPath.value)
    require eok
    let bidStr = explicitIdOf(el)
    require bidStr.len > 0
    var probed = false
    for i in 0 ..< 40:
      h.frame(WidgetInput(pointer: h.pointer), pollDrag = true)
      if not h.rt.optimistic:
        continue
      let bb = h.ui.gui.widgetBounds(widgetId(bidStr))
      if bb.isNone:
        continue
      h.ui.gui.damageAll()
      h.frame(WidgetInput(pointer: h.pointer), pollDrag = true)
      check h.rt.optimistic
      let pixels = h.artist.readPixels(h.canvas)
      let fld = h.ui.theme.field
      var fieldPx = 0
      for yy in int(bb.get.y) ..< int(bb.get.y + bb.get.h):
        for xx in int(bb.get.x) ..< int(bb.get.x + bb.get.w):
          let q = pixels[yy * 1280 + xx]
          if int(q.r) == int(fld.r * 255) and int(q.g) == int(fld.g * 255) and
              int(q.b) == int(fld.b * 255):
            inc fieldPx
      check fieldPx > 5000
      ## identity with the real frame: BaseContainer padding/gap
      ## applied (button inset 20px, below label+gap), backdrop is
      ## the server clear color, selection outline present
      let cb = h.ui.gui.widgetBounds(widgetId(canvasKey))
      require cb.isSome
      check abs(bb.get.x - (cb.get.x + 20)) < 1.5'f32
      check abs(bb.get.y - (cb.get.y + 20 + 28 + 8)) < 1.5'f32
      let bg = h.ui.theme.background
      let corner = pixels[int(cb.get.y + 5) * 1280 + int(cb.get.x + 5)]
      proc byteOf(v: float32): int = int(v * 255)
      proc nearByte(q: auto; c: auto): bool =
        abs(int(q.r) - byteOf(c.r)) <= 2 and abs(int(q.g) - byteOf(c.g)) <= 2 and
          abs(int(q.b) - byteOf(c.b)) <= 2
      check nearByte(corner, bg)
      let acc = h.ui.theme.accent
      var accentPx = 0
      for yy in int(bb.get.y) - 2 ..< int(bb.get.y) + 2:
        for xx in int(bb.get.x) ..< int(bb.get.x + bb.get.w):
          let q = pixels[yy * 1280 + xx]
          if nearByte(q, acc):
            inc accentPx
      check accentPx > 10
      probed = true
      break
    check probed
    discard frameBefore
  test "optimistic survives moving nodes between containers":
    var h = startHarness()
    let root = createTempDir("uisnap-opt-moves-", "", "/tmp/opencode")
    h.rt.previewRoot = root
    h.rt.supervisor = newHotloadSupervisor(root, "src/main.nim",
      root / "bin" / ".hotload.sock")
    defer:
      try:
        stopRuntime(h.rt)
      except CatchableError:
        discard
      try:
        removeDir(root)
      except OSError:
        discard
      h.artist.close()
      sdl3.quit()
    let src = """
widget RootView() -> WidgetNode {.Region.}:
  Column([Row([Label("a"), Label("b")]), Label("tail")], gap = 8'px)
"""
    openSource(h.m, h.st, src, "sample.nim")
    selectPath(h.m, h.st, @[0])
    h.rt.defsHashReal = defsHash(h.m)
    proc step(h: var Harness) =
      h.frame(WidgetInput(pointer: h.pointer), pollDrag = true)
      h.frame(WidgetInput(pointer: h.pointer), pollDrag = true)
      h.ui.gui.damageAll()
      h.frame(WidgetInput(pointer: h.pointer), pollDrag = true)
      check h.rt.optimistic
    h.idleFrame()
    h.settle()
    insertChild(h.m, h.st, "Button")
    step(h)
    selectPath(h.m, h.st, @[0, 0])
    insertChild(h.m, h.st, "Button")
    step(h)
    selectPath(h.m, h.st, @[0])
    insertChild(h.m, h.st, "Label")
    step(h)
    selectPath(h.m, h.st, @[0, 0])
    moveChildTo(h.m, h.st, @[0], 0, 2)
    step(h)
    selectPath(h.m, h.st, @[1])
    moveSelected(h.m, h.st, -1)
    step(h)
    moveSelected(h.m, h.st, 1)
    step(h)
    ## regression: move the Row's first Label out to the front of
    ## the Column. Its occurrence-based region id stays the same
    ## while its placeholder owner changes Row -> Column; the
    ## ancestor places first, so the stale owner record used to
    ## crash layout with a duplicate widget ID (runtime.nim
    ## placeBoxes owner check).
    var rowPath, labelPath: seq[int]
    for fc in h.m.flatCalls:
      if fc.name == "Row" and rowPath.len == 0:
        rowPath = fc.path
      if fc.name == "Label" and rowPath.len > 0 and labelPath.len == 0 and
          fc.path.len == rowPath.len + 1 and
          fc.path[0 ..< rowPath.len] == rowPath:
        labelPath = fc.path
    require rowPath.len > 0 and labelPath.len > 0
    let colPath = rowPath[0 ..< rowPath.len - 1]
    moveOntoTreeRow(h.m, h.st, labelPath, colPath)
    step(h)
    var colKids = 0
    for fc in h.m.flatCalls:
      if fc.path.len == colPath.len + 1 and
          fc.path[0 ..< colPath.len] == colPath:
        inc colKids
    require colKids > 1
    moveChildTo(h.m, h.st, colPath, colKids - 1, 0)
    step(h)
    let doc = renderDoc(h.m.doc)
    check doc.count("\"a\"") + doc.count("\"b\"") + doc.count("\"tail\"") >= 3

include ./todoUiFlow
