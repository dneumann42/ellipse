import std/[options, unittest]
import ellipse/ui/widgets

var view = rect(0, 0, 1280, 720)

type Harness = object
  ui: WidgetUi
  pointer: Vec2
  vertical: bool
  boxH: float32 ## when > 0, the split view gets this fixed height
                 ## inside the taller window (container < viewport)

var nowNs: int64
var splitSize: float32
var dragState: SplitViewState

proc paneBox(id: string): WidgetNode =
  let wid = widgetId(id)
  currentUi().gui.build:
    box(wid, id = wid, width = 200'px, height = 50'px):
      fill(theme.field, 6)

proc frame(h: var Harness; input: WidgetInput) =
  nowNs += 16_666_667
  h.ui.gui.runtime.flashes.setLen(0)
  h.ui.beginWidgets(view, view, input)
  var splitNode = SplitView("split", paneBox("split/top"),
    paneBox("split/bottom"), splitSize, dragState,
    vertical = h.vertical, defaultSize = 300'f32)
  if h.boxH > 0:
    splitNode.setNodeSize(px(0), px(h.boxH))
    splitNode = splitNode.withSizing(grow = 0, shrink = 0,
      limits = SizeLimits(min: px(0)))
  let tree = h.ui.build:
    Column(gap = 0'px, grow = 1, limits = SizeLimits(min: px(0))):
      insert splitNode
  h.ui.gui.resolveOnly(tree)

proc idle(h: var Harness) =
  h.frame(WidgetInput(pointer: h.pointer))

proc settle(h: var Harness) =
  for i in 0 ..< 240:
    h.idle()
    if h.ui.gui.nextWake().isNone and not h.ui.gui.frameWanted(): break

proc bounds(h: Harness; key: string): Rect =
  let b = h.ui.gui.widgetBounds(widgetId(key))
  doAssert b.isSome, "no bounds for " & key
  b.get

proc center(h: Harness; key: string): Vec2 =
  let b = h.bounds(key)
  b.xy + b.wh * 0.5'f32

proc dragDivider(h: var Harness; delta: Vec2) =
  ## press the divider center, travel in held steps, release
  let c = h.center("split/divider")
  h.pointer = c
  h.frame(WidgetInput(pointer: c, pressed: some(c), held: true))
  for i in 1 .. 6:
    let p = c + delta * (i.float32 / 6'f32)
    h.pointer = p
    h.frame(WidgetInput(pointer: p, held: true))
  h.frame(WidgetInput(pointer: c + delta))
  h.settle()

proc startHarness(vertical = true): Harness =
  nowNs = 0
  splitSize = 0
  dragState = SplitViewState()
  result.ui = newWidgetUi()
  result.ui.theme = darkWidgets()
  result.ui.gui.runtime.clock.source = proc(): int64 = nowNs
  result.ui.gui.debug = true
  result.pointer = vec2(-1, -1)
  result.vertical = vertical

suite "splitview":
  test "vertical: panes stack around the divider at the seeded size":
    var h = startHarness()
    h.idle()
    h.settle()
    check splitSize == 300'f32
    check h.bounds("split/top").h == 300'f32
    check h.bounds("split/divider").h == 6'f32
    check h.bounds("split/divider").y == h.bounds("split/top").y + 300'f32
    check h.bounds("split/bottom").y ==
      h.bounds("split/divider").y + 6'f32
    check h.bounds("split/bottom").h == 720'f32 - 307'f32 ## 306 + 1px measure strip
    ## hovering the divider advertises the vertical resize cursor
    h.pointer = h.center("split/divider")
    h.idle()
    check h.ui.gui.runtime.currentCursor() == CursorKind.NsResize

  test "vertical: dragging the divider resizes the first pane":
    var h = startHarness()
    h.idle()
    h.settle()
    h.dragDivider(vec2(0, 60))
    check splitSize == 360'f32
    check h.bounds("split/top").h == 360'f32
    check h.bounds("split/bottom").h == 720'f32 - 367'f32
    ## after release, plain pointer motion does not resize further
    let c = h.center("split/divider")
    h.pointer = c + vec2(0, 40)
    h.idle()
    h.settle()
    check splitSize == 360'f32

  test "vertical: drag clamps to min pane sizes at both extremes":
    var h = startHarness()
    h.idle()
    h.settle()
    h.dragDivider(vec2(0, -2000))
    check splitSize == 64'f32
    check h.bounds("split/top").h == 64'f32
    h.dragDivider(vec2(0, 2000))
    check splitSize == 720'f32 - 6'f32 - 1'f32 - 64'f32
    check h.bounds("split/bottom").h == 64'f32

  test "vertical: clamp uses the measured container, not the window":
    var h = startHarness()
    h.boxH = 400'f32
    h.idle()
    h.settle()
    check h.bounds("split/top").h == 300'f32
    check h.bounds("split/bottom").h == 400'f32 - 307'f32
    h.dragDivider(vec2(0, 2000))
    ## a viewport-based clamp would allow ~649; the 400px container
    ## (measured via the trailing strip) caps at 400 - 6 - 1 - 64
    check splitSize == 400'f32 - 71'f32
    check h.bounds("split/bottom").h == 64'f32

  test "horizontal: panes sit side by side and the divider drags along X":
    var h = startHarness(vertical = false)
    h.idle()
    h.settle()
    check splitSize == 300'f32
    check h.bounds("split/top").w == 300'f32
    check h.bounds("split/divider").w == 6'f32
    check h.bounds("split/bottom").x ==
      h.bounds("split/divider").x + 6'f32
    h.pointer = h.center("split/divider")
    h.idle()
    check h.ui.gui.runtime.currentCursor() == CursorKind.EwResize
    h.dragDivider(vec2(50, 0))
    check splitSize == 350'f32
    check h.bounds("split/top").w == 350'f32
    check h.bounds("split/bottom").w == 1280'f32 - 357'f32
