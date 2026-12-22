import std/[monotimes, options, sequtils, tables, unittest]
import ellipse/ui/widgets

const view = rect(0, 0, 1280, 720)

type Harness = ref object
  ui: WidgetUi
  data: seq[TreeNode]
  expanded: seq[string]
  selected: string
  scroll: ScrollPosition
  drag: TreeDragState
  picked: seq[string]
  buttonPressed: seq[string]
  noTooltips: bool
  reordered: seq[tuple[nodeId: string, fromIndex, toIndex: int]]

proc items(): seq[TreeNode] =
  @[treeNode("World", @[
      treeNode("Region A", @[treeLeaf("Layer 1"), treeLeaf("Layer 2")],
               id = "region/a"),
      treeLeaf("Door", id = "door/a")], id = "world"),
    treeLeaf("Orphan", id = "orphan")]

proc frame(h: Harness; input: WidgetInput) =
  h.ui.beginWidgets(view, view, input)
  let tree = handleEvents:
    event TreePicked(e): h.picked.add e.nodeId
    event TreeButtonPressed(e): h.buttonPressed.add e.nodeId
    event TreeReordered(e):
      h.reordered.add (e.nodeId, e.fromIndex, e.toIndex)
      let layer = h.data[0].children[0].children[e.fromIndex]
      h.data[0].children[0].children.delete(e.fromIndex)
      h.data[0].children[0].children.insert(layer, e.toIndex.Natural)
    h.ui.build:
      Tree(widgetId("tree"), "tree", h.data, h.expanded, h.selected,
           h.scroll,
           proc(nodeId: string): bool {.closure.} =
             nodeId == "0/0/0" or nodeId == "0/0/1",
           h.drag, visibleRows = 10, width = 280,
           tooltips = not h.noTooltips)
  h.ui.gui.resolveOnly(tree)

proc itemsWithButtons(): seq[TreeNode] =
  @[treeNode("World", @[
      treeNode("Region A", @[
        treeLeaf("Layer 1", button = "+"),
        treeLeaf("Layer 2")], id = "region/a", button = "+",
        buttonTip = "New layer")], id = "world", button = "+",
      buttonTip = "New region")]

proc buttonPoint(h: Harness; index: int): Vec2 =
  ## centre of the trailing row button, from the previous frame's
  ## row bounds (the same geometry the widget hit-tests)
  let bounds = h.ui.gui.widgetBounds(childId("tree", $index))
  doAssert bounds.isSome, "no bounds for tree row " & $index
  vec2(bounds.get.x + bounds.get.w - treeButtonMargin - treeButtonWidth / 2,
       bounds.get.y + bounds.get.h / 2)

proc idle(h: Harness) =
  h.frame(WidgetInput(pointer: vec2(-1, -1)))

proc settle(h: Harness) =
  for i in 0 ..< 4:
    if not h.ui.gui.frameWanted(): break
    h.idle()

proc start(expanded: seq[string]): Harness =
  result = Harness(ui: newWidgetUi(), data: items(), expanded: expanded)
  result.idle()
  result.settle()

proc rowPoint(h: Harness; index: int; twisty = false; depth = 0): Vec2 =
  let bounds = h.ui.gui.widgetBounds(childId("tree", $index))
  doAssert bounds.isSome, "no bounds for tree row " & $index
  if twisty:
    vec2(bounds.get.x + 4'f32 + depth.float32 * 14'f32 + 8'f32,
         bounds.get.y + bounds.get.h * 0.5'f32)
  else:
    bounds.get.xy + bounds.get.wh * 0.5'f32

proc click(h: Harness; point: Vec2) =
  h.frame(WidgetInput(pointer: point, pressed: some(point), held: true))
  h.frame(WidgetInput(pointer: point))
  h.settle()

proc key(h: Harness; kind: KeyEventKind) =
  h.frame(WidgetInput(pointer: vec2(-1, -1),
                      keys: @[KeyEvent(kind: kind)]))
  h.settle()

suite "tree rows":
  test "collapsed branches hide their children":
    let rows = visibleTreeRows(items(), @[])
    check rows.mapIt(it.label) == @["World", "Orphan"]
    check rows[0].hasChildren
    check not rows[0].expanded
    check rows[1].parentId == ""

  test "expanded branches show children with paths and parents":
    let rows = visibleTreeRows(items(), @["world", "region/a"])
    check rows.mapIt(it.label) ==
      @["World", "Region A", "Layer 1", "Layer 2", "Door", "Orphan"]
    check rows[2].nodeId == "0/0/0"
    check rows[2].parentId == "region/a"
    check rows[2].depth == 2
    check not rows[2].hasChildren

  test "ids, fully-expanded state and toggling":
    check treeNodeIds(items()) ==
      @["world", "region/a", "0/0/0", "0/0/1", "door/a", "orphan"]
    check expandedTreeNodes(items()) == @["world", "region/a"]
    var expanded = @["world"]
    toggleTreeNode(expanded, "region/a")
    check expanded == @["world", "region/a"]
    toggleTreeNode(expanded, "region/a")
    check expanded == @["world"]

suite "tree widget":
  test "clicking a row selects it and emits TreePicked":
    var h = start(@["world"])
    h.click(h.rowPoint(1))
    check h.selected == "region/a"
    check h.picked == @["region/a"]

  test "clicking a twisty expands and collapses without selecting":
    var h = start(@["world"])
    h.click(h.rowPoint(1, twisty = true, depth = 1))
    check "region/a" in h.expanded
    check h.selected == ""
    check h.ui.gui.widgetBounds(childId("tree", "2")).isSome
    h.click(h.rowPoint(1, twisty = true, depth = 1))
    check "region/a" notin h.expanded
    check h.ui.gui.widgetBounds(childId("tree", "4")).isNone

  test "arrow keys move, expand and collapse":
    var h = start(@["world"])
    h.click(h.rowPoint(0))
    check h.selected == "world"
    h.key(Down)
    check h.selected == "region/a"
    h.key(Down)
    check h.selected == "door/a"
    h.key(Up)
    check h.selected == "region/a"
    h.key(Right)
    check "region/a" in h.expanded
    h.key(Right)
    check h.selected == "0/0/0"
    h.key(Left)
    check h.selected == "region/a"

  test "wheel scrolling animates through the spring":
    var leaves: seq[TreeNode]
    for i in 0 ..< 20:
      leaves.add treeLeaf("L" & $i, id = "l" & $i)
    var h = Harness(ui: newWidgetUi(),
      data: @[treeNode("W", leaves, id = "w")], expanded: @["w"])
    h.idle()
    h.settle()
    doAssert h.ui.gui.widgetBounds(childId("tree", "0")).get.h == 24'f32
    var nowNs = getMonoTime().ticks
    h.ui.gui.runtime.clock.source = proc(): int64 = nowNs
    proc stepFrame() =
      nowNs += 16_666_667
      h.idle()
    h.frame(WidgetInput(pointer: vec2(10, 10), wheel: vec2(0, -1)))
    stepFrame()
    # The spring translates the first row partially above the viewport.
    check h.scroll.offset == 48'f32
    check h.scroll.shownOffset > 0 and h.scroll.shownOffset < 48
    let mid = h.ui.gui.widgetBounds(childId("tree", "0")).get
    check mid.h == treeRowHeight
    check mid.y == -h.scroll.shownOffset
    check h.ui.gui.runtime.layout.occluded(childId("tree", "0"), mid.x + 1, mid.y + 1)
    for i in 0 ..< 120:
      stepFrame()
    check h.ui.gui.widgetBounds(childId("tree", "0")).isNone
    check h.ui.gui.widgetBounds(childId("tree", "2")).get.y == 0
    # Elastic travel past the top moves the row down at its natural height.
    for i in 0 ..< 3:
      h.frame(WidgetInput(pointer: vec2(10, 10), wheel: vec2(0, 1)))
      stepFrame()
    var deepest = 0'f32
    for i in 0 ..< 150:
      stepFrame()
      deepest = min(deepest, h.scroll.shownOffset)
      let row = h.ui.gui.widgetBounds(childId("tree", "0")).get
      check row.h == treeRowHeight
      check row.y == -h.scroll.shownOffset
    check deepest < 0
    check h.scroll.shownOffset == 0

  test "drop index among siblings":
    let rows = visibleTreeRows(items(), @["world", "region/a"])
    check dragDropIndex(rows, "region/a", "0/0/0", 4) == (0, 1)
    check dragDropIndex(rows, "region/a", "0/0/1", 2) == (1, 0)
    check dragDropIndex(rows, "region/a", "0/0/0", 3) == (0, 0)
    check dragDropIndex(rows, "region/a", "0/0/0", 0) == (0, 0)

  test "dragging a layer reorders its siblings":
    var h = start(@["world", "region/a"])
    let startPt = h.rowPoint(2)
    h.frame(WidgetInput(pointer: startPt, pressed: some(startPt), held: true))
    check h.drag.active
    check h.drag.nodeId == "0/0/0"
    let target = h.rowPoint(3) + vec2(0, 10)
    h.frame(WidgetInput(pointer: target, held: true))
    check h.drag.targetIndex == 1
    h.frame(WidgetInput(pointer: target, pointerReleased: some(target)))
    h.settle()
    h.idle()
    check not h.drag.active
    check h.reordered == @[("0/0/0", 0, 1)]
    let labels = visibleTreeRows(h.data, @["world", "region/a"]).mapIt(it.label)
    check labels[2] == "Layer 2"
    check labels[3] == "Layer 1"

  test "release uses the final pointer and a drop outside the tree cancels":
    let h = start(@["world", "region/a"])
    let source = h.rowPoint(2)
    let target = h.rowPoint(3) + vec2(0, 10)
    h.frame(WidgetInput(pointer: source, pressed: some(source), held: true))
    h.frame(WidgetInput(pointer: target, held: true))
    let outside = vec2(view.w - 5, target.y)
    h.frame(WidgetInput(pointer: outside, pointerReleased: some(outside)))
    check not h.drag.active
    check h.reordered.len == 0

    h.frame(WidgetInput(pointer: source, pressed: some(source), held: true))
    h.frame(WidgetInput(pointer: target, pointerReleased: some(target)))
    check not h.drag.active
    check h.reordered == @[("0/0/0", 0, 1)]

  test "a row button emits TreeButtonPressed without picking or dragging":
    var h = Harness(ui: newWidgetUi(), data: itemsWithButtons(),
                    expanded: @["world"])
    h.idle()
    h.settle()
    let point = h.buttonPoint(1)
    h.frame(WidgetInput(pointer: point, pressed: some(point), held: true))
    check h.buttonPressed == @["region/a"]
    check not h.drag.active
    h.frame(WidgetInput(pointer: point, pointerReleased: some(point)))
    h.settle()
    check h.buttonPressed == @["region/a"]
    check h.selected == ""
    check h.picked.len == 0
    check h.expanded == @["world"]

    # on a draggable row the button press must not start a drag either
    var h2 = Harness(ui: newWidgetUi(), data: itemsWithButtons(),
                     expanded: @["world", "region/a"])
    h2.idle()
    h2.settle()
    let layerPoint = h2.buttonPoint(2)
    h2.frame(WidgetInput(pointer: layerPoint, pressed: some(layerPoint),
                         held: true))
    check h2.buttonPressed == @["0/0/0"]
    check not h2.drag.active
    h2.frame(WidgetInput(pointer: layerPoint,
                         pointerReleased: some(layerPoint)))
    h2.settle()
    check h2.selected == ""
    check h2.reordered.len == 0

  test "the button spot on a buttonless row still selects":
    var h = start(@["world"])
    h.click(h.buttonPoint(1))
    check h.selected == "region/a"
    check h.buttonPressed.len == 0

  test "tooltips=false registers no row, twisty or button tips":
    var on = Harness(ui: newWidgetUi(), data: itemsWithButtons(),
                     expanded: @["world"])
    on.idle()
    on.settle()
    check on.ui.tips.len > 0

    var off = Harness(ui: newWidgetUi(), data: itemsWithButtons(),
                      expanded: @["world"], noTooltips: true)
    off.idle()
    off.settle()
    check off.ui.tips.len == 0
    off.click(off.rowPoint(1))
    check off.selected == "region/a"

  test "stale ids are pruned":
    var h = start(@["world", "gone"])
    h.selected = "gone"
    h.ui.gui.damageAll()
    h.frame(WidgetInput(pointer: h.rowPoint(0)))
    h.settle()
    check h.expanded == @["world"]
    check h.selected == ""

# unittest runs suites at exit
