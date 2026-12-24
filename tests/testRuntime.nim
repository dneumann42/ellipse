import std/[options, os, random, sequtils, times, unittest]
import bumpy, sdl3
import ellipse/ui/widgets
import ellipse/ui/widgets/debugOverlay
import ellipse/platform/video

const View = rect(0, 0, 400, 300)
const Second = 1_000_000_000'i64

var clockNs: int64

proc fresh(): WidgetUi =
  result = newWidgetUi()
  result.gui.runtime.clock.source = proc(): int64 = clockNs

proc idle(): WidgetInput = WidgetInput(pointer: vec2(-1, -1))

proc at(x, y: float32): WidgetInput = WidgetInput(pointer: vec2(x, y))

proc frame(ui: var WidgetUi; input: WidgetInput;
           body: proc(): WidgetNode): WidgetNode =
  ui.beginWidgets(View, View, input)
  result = ui.build:
    body()
  ui.gui.resolveOnly(result)

proc frame(ui: var WidgetUi; body: proc(): WidgetNode): WidgetNode =
  ui.frame(idle(), body)

proc frame(ui: var WidgetUi; viewport: bumpy.Rect;
           body: proc(): WidgetNode): WidgetNode =
  ui.beginWidgets(viewport, viewport, idle())
  result = ui.build:
    body()
  ui.gui.resolveOnly(result)

proc fixed(name: string; w, h: float32): WidgetNode =
  box(widgetId(name), width = px(w), height = px(h), id = widgetId(name))

var parentRuns, childRuns, siblingRuns: int

type Shop = object
  status: Watched[string]
  items: int

var statusRuns, otherRuns: int

widget StatusView(shop: Shop) -> WidgetNode {.Region.}:
  watches shop.status
  inc statusRuns
  box(widgetId("status/View"), width = px(10 + shop.status.len.float32), height = 20'px,
      id = widgetId("status/View"))

widget OtherView(shop: Shop) -> WidgetNode {.Region.}:
  inc otherRuns
  box(widgetId("other/View"), width = 30'px, height = 20'px, id = widgetId("other/View"))

widget Counter(count: var int) -> WidgetNode {.Region.}:
  var pressed = false
  var button: WidgetNode
  handleEvents:
    event Pressed:
      pressed = true
    button = Button(widgetId("counter/add"), "Add")
  if pressed: inc count
  row([button, Label( $count)])
var islandWidth = 40'f32
var tint = color(1, 0, 0)

suite "incremental runtime":
  setup:
    clockNs = 0
    parentRuns = 0
    childRuns = 0
    siblingRuns = 0
    islandWidth = 40
    tint = color(1, 0, 0)

  test "a region with unchanged deps keeps its result without running":
    var ui = fresh()
    var deps = 1
    proc page(): WidgetNode =
      let stats = region(widgetId("stats"), onChange(), deps = deps):
        inc childRuns
        fixed("stats/body", 50, 20)
      column([stats, fixed("after", 10, 10)])
    discard ui.frame(page)
    discard ui.frame(page)
    check childRuns == 1
    check widgetBounds(widgetId("stats/body")).get == rect(0, 0, 400, 20)
    deps = 2
    discard ui.frame(page)
    check childRuns == 2

  test "an island runs alone on its time grid and never drifts":
    var ui = fresh()
    proc page(): WidgetNode =
      region(widgetId("panel"), onChange(), deps = 0):
        inc parentRuns
        let clock = island(widgetId("clock"), every(initDuration(seconds = 1))):
          inc childRuns
          fixed("clock/face", 30, 10)
        row([clock, fixed("panel/rest", 20, 10)])
    discard ui.frame(page)
    check parentRuns == 1 and childRuns == 1
    clockNs = Second div 2
    check not ui.gui.frameWanted()
    check ui.gui.nextWake().get == Second
    clockNs = Second
    check ui.gui.frameWanted()
    discard ui.frame(page)
    check parentRuns == 1 and childRuns == 2
    clockNs = 2 * Second + Second * 3 div 10
    discard ui.frame(page)
    check childRuns == 3
    check ui.gui.nextWake().get == 3 * Second
    check widgetBounds(widgetId("clock/face")).get == rect(0, 0, 30, 300)

  test "everyFrames counts display ticks":
    var ui = fresh()
    proc page(): WidgetNode =
      island(widgetId("ticker"), everyFrames(20)):
        inc childRuns
        fixed("ticker/face", 10, 10)
    discard ui.frame(page)
    check ui.gui.nextWake().get == 20 * 16_666_667'i64

  test "mixed cadence sleeps until the earliest deadline":
    var ui = fresh()
    var animate = true
    proc page(): WidgetNode =
      let fast = region(widgetId("fast"), (if animate: everyFrame() else: onChange())):
        inc childRuns
        fixed("fast/face", 10, 10)
      let slow = region(widgetId("slow"), every(initDuration(seconds = 1))):
        inc siblingRuns
        fixed("slow/face", 10, 10)
      row([fast, slow])
    discard ui.frame(page)
    check ui.gui.nextWake().get == DefaultPeriod
    clockNs = DefaultPeriod - 1
    check not ui.gui.frameWanted()
    clockNs = DefaultPeriod
    check ui.gui.frameWanted()
    discard ui.frame(page)
    check childRuns == 2 and siblingRuns == 1
    animate = false
    ui.gui.requestFrame()
    discard ui.frame(page)
    check not ui.gui.frameWanted()
    check ui.gui.takePresent()
    check ui.gui.nextWake().get == Second
    clockNs = Second
    discard ui.frame(page)
    check childRuns == 2 and siblingRuns == 2

  test "an animation wake goes away when its region is replaced":
    var ui = fresh()
    var animate = true
    proc page(): WidgetNode =
      if animate:
        region(widgetId("animated")):
          keepAnimating(currentUi())
          keepAnimating(currentUi())
          fixed("animated/face", 10, 10)
      else:
        region(widgetId("Replacement")):
          fixed("Replacement/face", 10, 10)
    discard ui.frame(page)
    check ui.gui.nextWake().get == DefaultPeriod
    animate = false
    discard ui.frame(proc(): WidgetNode = fixed("between", 10, 10))
    discard ui.frame(page)
    check ui.gui.nextWake().isNone

  test "diagnostics can wake independently and report idle FPS":
    var ui = fresh()
    discard ui.frame(proc(): WidgetNode = fixed("face", 10, 10))
    ui.gui.debug = true
    check ui.debugOverlayDue(clockNs)
    check not ui.gui.frameWanted()
    ui.gui.runtime.debugOverlayPending = false
    ui.gui.runtime.noteUiPresent(0)
    ui.gui.runtime.noteUiPresent(DefaultPeriod)
    ui.gui.runtime.debugPaintAt = DefaultPeriod
    ui.gui.runtime.debugPaintFps = 2
    check ui.gui.runtime.uiFps(DefaultPeriod) == 2
    check ui.debugOverlayWake(DefaultPeriod).get == DefaultPeriod + Second
    clockNs = DefaultPeriod + Second
    check ui.debugOverlayDue(clockNs)
    check ui.gui.runtime.uiFps(clockNs) == 0
    check not ui.gui.frameWanted()

  test "a region that checks hover runs on enter and leave only":
    var ui = fresh()
    proc page(): WidgetNode =
      region(widgetId("page"), onChange(), deps = 0):
        let card = island(widgetId("card")):
          inc childRuns
          let face = fixed("card/face", 100, 50)
          discard over(id(face), vec2(-1, -1))
          face
        column([card, fixed("page/rest", 100, 50)])
    discard ui.frame(page)
    check childRuns == 1
    discard ui.frame(at(10, 10), page)
    check childRuns == 2
    discard ui.frame(at(20, 20), page)
    check childRuns == 2
    discard ui.frame(at(20, 200), page)
    check childRuns == 3
    discard ui.frame(at(30, 220), page)
    check childRuns == 3

  test "a still middle-button press reruns a region that reads it":
    var ui = fresh()
    var seenPressed = PointerButton.None
    var seenReleased = PointerButton.None
    proc page(): WidgetNode =
      region(widgetId("page"), onChange(), deps = 0):
        let card = island(widgetId("card")):
          inc childRuns
          seenPressed = input.pressedButton
          seenReleased = input.releasedButton
          discard input.middleHeld
          fixed("card/face", 100, 50)
        column([card, fixed("page/rest", 100, 50)])
    discard ui.frame(at(10, 10), page)
    check childRuns == 1
    discard ui.frame(at(20, 20), page)
    discard ui.frame(at(20, 20), page)
    let settledRuns = childRuns
    discard ui.frame(WidgetInput(pointer: vec2(20, 20), pressedButton: PointerButton.Middle,
                                 middleHeld: true), page)
    check childRuns == settledRuns + 1
    check seenPressed == PointerButton.Middle
    discard ui.frame(WidgetInput(pointer: vec2(20, 20),
                                 releasedButton: PointerButton.Middle), page)
    check seenReleased == PointerButton.Middle

  test "invalidate reruns one region":
    var ui = fresh()
    proc page(): WidgetNode =
      region(widgetId("page"), onChange(), deps = 0):
        let a = island(widgetId("a")):
          inc childRuns
          fixed("a/face", 10, 10)
        let b = island(widgetId("b")):
          inc siblingRuns
          fixed("b/face", 10, 10)
        row([a, b])
    discard ui.frame(page)
    check not ui.gui.frameWanted()
    ui.gui.invalidate(widgetId("b"))
    check ui.gui.frameWanted()
    discard ui.frame(page)
    check childRuns == 1 and siblingRuns == 2
    check not ui.gui.frameWanted()

  test "a size change inside an island moves its siblings":
    var ui = fresh()
    proc page(): WidgetNode =
      region(widgetId("bar"), onChange(), deps = 0):
        inc parentRuns
        let grows = island(widgetId("grows"), every(initDuration(seconds = 1))):
          box(widgetId("grows/face"), width = px(islandWidth), height = 10'px,
              id = widgetId("grows/face"))
        row([grows, fixed("bar/next", 20, 10)], align = AlignStart)
    discard ui.frame(page)
    check widgetBounds(widgetId("bar/next")).get.x == 40
    islandWidth = 90
    clockNs = Second
    discard ui.frame(page)
    check parentRuns == 1
    check widgetBounds(widgetId("grows/face")).get == rect(0, 0, 90, 10)
    check widgetBounds(widgetId("bar/next")).get.x == 90

  test "regions that are no longer declared are collected":
    var ui = fresh()
    var show = true
    proc page(): WidgetNode =
      var nodes = @[fixed("keep", 10, 10)]
      if show:
        let gone = region(widgetId("gone"), onChange(), deps = 0):
          fixed("gone/face", 10, 10)
        nodes.add gone
      column(nodes)
    discard ui.frame(page)
    check rt.regionCount == 2
    check widgetBounds(widgetId("gone/face")).isSome
    show = false
    discard ui.frame(page)
    check rt.regionCount == 1
    check widgetBounds(widgetId("gone/face")).isNone
    check widgetBounds(widgetId("gone")).isNone

  test "automatic IDs are scoped to their island":
    var ui = fresh()
    proc face(): WidgetNode =
      currentUi().gui.build:
        box(WidgetId(), width = 10'px, height = 10'px)
    proc page(): WidgetNode =
      region(widgetId("pair"), onChange(), deps = 0):
        let a = island(widgetId("left"), every(initDuration(seconds = 1))):
          inc childRuns
          row([face()])
        let b = island(widgetId("right")):
          row([face()])
        row([a, b], align = AlignStart)
    discard ui.frame(page)
    clockNs = Second
    discard ui.frame(page)
    check childRuns == 2
    check widgetBounds(widgetId("left")).get.x == 0
    check widgetBounds(widgetId("right")).get.x == 10

  test "focus and tab order survive skipped regions":
    var ui = fresh()
    proc page(): WidgetNode =
      let first = Button(widgetId("first"), "First")
      let form = region(widgetId("form"), onChange(), deps = 0):
        inc childRuns
        column([Button(widgetId("Second"), "Second"),
                Button(widgetId("third"), "Third")])
      column([first, form, Button(widgetId("fourth"), "Fourth")])
    proc tab(): WidgetInput =
      WidgetInput(pointer: vec2(-1, -1), keys: @[Tab()])
    discard ui.frame(page)
    var order: seq[WidgetId]
    for i in 0 ..< 4:
      discard ui.frame(tab(), page)
      order.add ui.gui.focusedId
    check order == @[widgetId("first"), widgetId("Second"), widgetId("third"),
                     widgetId("fourth")]
    discard ui.frame(page)
    check ui.gui.focusedId == widgetId("fourth")

  test "hovering one button runs only that button":
    var ui = fresh()
    var fieldText = "hello"
    proc page(): WidgetNode =
      row([Button(widgetId("one"), "One"), Button(widgetId("two"), "Two"),
           TextField(widgetId("field"), fieldText, "Type")], gap = 10'px,
          align = AlignStart)
    discard ui.frame(page)
    discard ui.frame(page)
    check not ui.gui.frameWanted()
    let one = widgetBounds(widgetId("one")).get
    let two = widgetBounds(widgetId("two")).get
    discard ui.frame(at(one.x + 2, one.y + 2), page)
    check rt.stats.runs == 2
    discard ui.frame(at(one.x + 5, one.y + 3), page)
    check rt.stats.runs == 1
    discard ui.frame(at(two.x + 2, two.y + 2), page)
    check rt.stats.runs == 3
    discard ui.frame(at(390, 290), page)
    check rt.stats.runs == 2

  test "an island runs only the hovered branch and leaves on window exit":
    var ui = fresh()
    proc page(): WidgetNode =
      island(widgetId("panel")):
        inc parentRuns
        let hoveredChild = region(widgetId("hover-target")):
          inc childRuns
          discard hovered(widgetId("hover-face"))
          fixed("hover-face", 50, 20)
        let sibling = region(widgetId("sibling")):
          inc siblingRuns
          fixed("sibling-face", 50, 20)
        row([hoveredChild, sibling], align = AlignStart)
    discard ui.frame(page)
    let point = widgetBounds(widgetId("hover-face")).get.xy + vec2(2, 2)
    discard ui.frame(WidgetInput(pointer: point), page)
    check childRuns == 2 and siblingRuns == 1
    ui.routeInput(WidgetInput(pointer: point + vec2(1, 1)))
    check not ui.gui.frameWanted()
    let outside = WidgetInput(pointer: point, pointerOutside: true)
    ui.routeInput(outside)
    check ui.gui.frameWanted()
    discard ui.frame(outside, page)
    check childRuns == 3 and siblingRuns == 1

  test "a cursor-only hit changes the cursor without scheduling a frame":
    var ui = fresh()
    proc page(): WidgetNode =
      currentUi().noteCursor(widgetId("grip"), CursorKind.EwResize)
      fixed("grip", 50, 20)
    discard ui.frame(page)
    let point = widgetBounds(widgetId("grip")).get.xy + vec2(2, 2)
    ui.routeInput(WidgetInput(pointer: point))
    check ui.gui.runtime.currentCursor() == CursorKind.EwResize
    check not ui.gui.frameWanted()
    ui.routeInput(WidgetInput(pointer: point, pointerOutside: true))
    check ui.gui.runtime.currentCursor() == CursorKind.Default
    check not ui.gui.frameWanted()

  test "a popup changes hover under a stationary pointer":
    var ui = fresh()
    var popup, over: bool
    let face = widgetId("under/face")
    proc page(): WidgetNode =
      if popup:
        currentUi().gui.floatLayer(LayerSpec[WidgetId](key: widgetId("above"),
          node: fixed("above/face", 80, 40), anchor: face,
          point: AttachTopLeft, anchorPoint: AttachTopLeft))
      region(widgetId("under")):
        over = hovered(face)
        fixed("under/face", 80, 40)
    discard ui.frame(page)
    let point = widgetBounds(face).get.xy + vec2(2, 2)
    discard ui.frame(WidgetInput(pointer: point), page)
    check over
    popup = true
    discard ui.frame(WidgetInput(pointer: point), page)
    check ui.gui.frameWanted()
    discard ui.frame(WidgetInput(pointer: point), page)
    check not over
    popup = false
    discard ui.frame(WidgetInput(pointer: point), page)
    check ui.gui.frameWanted()
    discard ui.frame(WidgetInput(pointer: point), page)
    check over

  test "a table resize edge changes the cursor without rebuilding header content":
    var ui = fresh()
    ui.gui.setAnimationsEnabled(false)
    let header = widgetId("table/header")
    var width = 160'f32
    proc adornment(): WidgetNode =
      inc siblingRuns
      fixed("table/adornment", 8, 16)
    proc page(): WidgetNode =
      row([TableHeaderCell(header, "Name", width, resizable = true,
                          leading = adornment, trailing = nil)], align = AlignStart)
    discard ui.frame(page)
    let bounds = widgetBounds(header).get
    let title = WidgetInput(pointer: bounds.xy + vec2(25, 10))
    ui.routeInput(title)
    discard ui.frame(title, page)
    check siblingRuns == 1
    check ui.gui.runtime.currentCursor() == CursorKind.Pointer
    let grip = WidgetInput(pointer: bounds.xy + vec2(bounds.w - 2, 10))
    ui.routeInput(grip)
    check ui.gui.runtime.currentCursor() == CursorKind.EwResize
    check not ui.gui.frameWanted()

  test "hovering a tooltip anchor does not rerun its panel siblings":
    var ui = fresh()
    proc page(): WidgetNode =
      region(widgetId("panel"), onChange(), deps = 0):
        inc parentRuns
        ui.tooltip(widgetId("panel/pop"), "Pop out")
        row([IconButton(widgetId("panel/pop"), IconX, flat = true),
             OtherView(Shop())], gap = 8'px, align = AlignStart)
    discard ui.frame(page)
    discard ui.frame(page)
    check parentRuns == 1 and otherRuns == 1
    let pop = widgetBounds(widgetId("panel/pop")).get
    discard ui.frame(at(pop.x + 3, pop.y + 3), page)
    check otherRuns == 1
    check rt.stats.runs <= 4
    discard ui.frame(at(pop.x + 4, pop.y + 4), page)
    discard ui.frame(idle(), page)
    check otherRuns == 1

  test "a handled event refreshes the parent's later children in the same frame":
    var ui = fresh()
    var count = 0
    var shown: seq[int]
    proc page(): WidgetNode = Counter( count)
    discard ui.frame(page)
    discard ui.frame(page)
    let add = widgetBounds(widgetId("counter/add")).get
    let press = vec2(add.x + 3, add.y + 3)
    discard ui.frame(WidgetInput(pointer: press, pressed: some(press), held: true), page)
    check count == 1
    check rt.stats.runs >= 3
    discard ui.frame(at(press.x, press.y), page)
    discard ui.frame(at(press.x, press.y), page)
    check not ui.gui.frameWanted()
    check count == 1

  test "a watched field reruns only the widgets that watch it":
    var ui = fresh()
    var shop = Shop(status: watched("ready"), items: 3)
    statusRuns = 0
    otherRuns = 0
    proc page(): WidgetNode =
      row([StatusView( shop), OtherView( shop)], align = AlignStart)
    discard ui.frame(page)
    discard ui.frame(page)
    check statusRuns == 1 and otherRuns == 1
    check not ui.gui.frameWanted()
    shop.items = 4
    check not ui.gui.frameWanted()
    shop.status := "ready"
    check not ui.gui.frameWanted()
    shop.status := "sold out"
    check ui.gui.frameWanted()
    discard ui.frame(page)
    check statusRuns == 2 and otherRuns == 1
    check widgetBounds(widgetId("status/View")).get.w == 18
    check not ui.gui.frameWanted()

  test "idle frames are not wanted and produce no damage":
    var ui = fresh()
    proc page(): WidgetNode =
      region(widgetId("page"), onChange(), deps = 0):
        let node = fixed("page/face", 40, 40)
        paint(node, PaintRect(fill: color(0, 0, 1)))
        node
    discard ui.frame(page)
    discard rt.takeDamage(View)
    check not ui.gui.frameWanted()
    discard ui.frame(page)
    check rt.takeDamage(View).rects.len == 0

  test "damage covers only the command that changed":
    var ui = fresh()
    proc page(): WidgetNode =
      region(widgetId("page"), onChange(), deps = 0):
        let still = island(widgetId("still")):
          let node = fixed("still/face", 40, 40)
          paint(node, PaintRect(fill: color(0, 1, 0)))
          node
        let blink = island(widgetId("blink"), every(initDuration(seconds = 1))):
          let node = fixed("blink/face", 40, 40)
          paint(node, PaintRect(fill: tint))
          node
        row([still, fixed("gap", 100, 40), blink], align = AlignStart)
    discard ui.frame(page)
    discard rt.takeDamage(View)
    tint = color(0, 0, 1)
    clockNs = Second
    discard ui.frame(page)
    let damage = rt.takeDamage(View)
    check not damage.full
    check damage.rects == @[rect(138, 0, 44, 42)]
    clockNs = 2 * Second
    discard ui.frame(page)
    check rt.takeDamage(View).rects.len == 0

  test "resizing the viewport relayouts kept regions without rerunning them":
    var ui = fresh()
    proc page(): WidgetNode =
      region(widgetId("page"), onChange(), deps = 0):
        inc childRuns
        let half = box(widgetId("page/half"), width = fraction(1, 2),
                     height = 20'px, id = widgetId("page/half"))
        column([half, fixed("page/fixed", 40, 20)], align = AlignStart)
    discard ui.frame(page)
    check childRuns == 1
    check widgetBounds(widgetId("page/half")).get.w == 200
    discard rt.takeDamage(View)
    let grownViewport = rect(0, 0, 460, 330)
    discard ui.frame(grownViewport, page)
    check childRuns == 1
    check widgetBounds(widgetId("page/half")).get.w == 230
    let grown = rt.takeDamage(grownViewport)
    check not grown.full
    check grown.rects.len > 0
    let shrunkViewport = rect(0, 0, 200, 150)
    discard ui.frame(shrunkViewport, page)
    check childRuns == 1
    check widgetBounds(widgetId("page/half")).get.w == 100
    let shrunk = rt.takeDamage(shrunkViewport)
    check not shrunk.full

  test "a region that reads the viewport reruns when it changes":
    var ui = fresh()
    proc page(): WidgetNode =
      region(widgetId("reader"), onChange(), deps = 0):
        inc childRuns
        let View = viewport()
        column([fixed("reader/face", View.w / 2, 20)], align = AlignStart)
    discard ui.frame(page)
    check childRuns == 1
    check widgetBounds(widgetId("reader/face")).get.w == 200
    discard ui.frame(page)
    check childRuns == 1
    let grownViewport = rect(0, 0, 800, 600)
    discard ui.frame(grownViewport, page)
    check childRuns == 2
    check widgetBounds(widgetId("reader/face")).get.w == 400
    discard ui.frame(grownViewport, page)
    check childRuns == 2

  test "changing the font size still reruns regions":
    var ui = fresh()
    proc page(): WidgetNode =
      region(widgetId("page"), onChange(), deps = 0):
        inc childRuns
        column([box(widgetId("page/face"), width = 40'px, height = 1'pt,
            id = widgetId("page/face"))], align = AlignStart)
    proc fontFrame(ui: var WidgetUi; fontSize: float32): WidgetNode =
      ui.gui.beginFrame(View, fontSize)
      result = ui.build:
        page()
      ui.gui.resolveOnly(result)
    discard ui.fontFrame(16)
    check childRuns == 1
    check ui.gui.widgetBounds(widgetId("page/face")).get.h == 16
    discard ui.fontFrame(16)
    check childRuns == 1
    discard ui.fontFrame(24)
    check childRuns == 2
    check ui.gui.widgetBounds(widgetId("page/face")).get.h == 24

suite "scene canvas":
  test "hosted scene sees the canvas rect as its window":
    var ui = fresh()
    var seenViewport = rect(0, 0, 0, 0)
    proc embedded(): WidgetNode =
      seenViewport = viewport()
      column([box(widgetId("canvas/face"), width = 0.5'vw, height = 0.5'vh,
                  id = widgetId("canvas/face"))],
             width = 1.0'vw, height = 1.0'vh, align = AlignStart)
    proc page(): WidgetNode =
      let side = box(widgetId("canvas/side"), width = 100'px, height = 1.0'vh,
                     id = widgetId("canvas/side"))
      let canvas = SceneCanvas(currentUi(),  "canvas/host"):
        embedded()
      row([side, canvas], gap = 0'px)
    discard ui.frame(page)
    discard ui.frame(page)
    check widgetBounds(widgetId("canvas/host")).get == rect(100, 0, 300, 300)
    check seenViewport == rect(100, 0, 300, 300)
    check widgetBounds(widgetId("canvas/face")).get == rect(100, 0, 150, 150)
    discard ui.frame(rect(0, 0, 300, 200), page)
    discard ui.frame(rect(0, 0, 300, 200), page)
    check widgetBounds(widgetId("canvas/host")).get == rect(100, 0, 200, 200)
    check seenViewport == rect(100, 0, 200, 200)
    check widgetBounds(widgetId("canvas/face")).get == rect(100, 0, 100, 100)

var scrollPageRuns: int
var scrollMode = OverflowMode.Auto

proc scrollerPage(): WidgetNode =
  region(widgetId("page")):
    inc scrollPageRuns
    currentUi().gui.build:
      column(grow = 1, overflowY = scrollMode):
        fixed("page/a", 100, 100)
        fixed("page/b", 100, 100)
        fixed("page/c", 100, 100)
        fixed("page/d", 100, 100)
        fixed("page/e", 100, 100)

proc scrollerRoot(): WidgetNode =
  currentUi().gui.build:
    column(grow = 1):
      scrollerPage()

proc settlePageScroll(ui: var WidgetUi; target: float32; cap = 120): int =
  ## advance the fake clock until the page spring lands exactly on target
  for i in 0 ..< cap:
    if rt.scrollMetrics(widgetId("page")).offset == target:
      return i
    clockNs += 16_666_667
    discard ui.frame(scrollerRoot)
  cap

suite "overflow scrollers":
  test "a consumed wheel does not wake an enclosing wheel reader":
    var ui = fresh()
    scrollMode = OverflowMode.Auto
    proc page(): WidgetNode =
      region(widgetId("wheel-parent")):
        inc parentRuns
        discard input.wheel
        scrollerRoot()
    parentRuns = 0
    discard ui.frame(page)
    discard ui.frame(page)
    let point = vec2(50, 150)
    discard ui.frame(WidgetInput(pointer: point, wheel: vec2(0, -2)), page)
    for _ in 0 ..< 50:
      clockNs += DefaultPeriod
      discard ui.frame(WidgetInput(pointer: point), page)
    check rt.scrollMetrics(widgetId("page")).offset > 0
    check parentRuns == 1

  test "overflow-y auto makes a filling scroller that wheel-scrolls by moving boxes":
    var ui = fresh()
    scrollMode = OverflowMode.Auto
    scrollPageRuns = 0
    discard ui.frame(scrollerRoot)
    discard ui.frame(scrollerRoot)
    discard ui.frame(scrollerRoot)
    let metrics = rt.scrollMetrics(widgetId("page"))
    check metrics.content == 500
    check metrics.page == 300
    check metrics.offset == 0
    check widgetBounds(widgetId("page/e")).get == rect(0, 400, 387, 100)
    let runsBefore = scrollPageRuns
    discard ui.frame(WidgetInput(pointer: vec2(50, 150), wheel: vec2(0, -2)),
      scrollerRoot)
    discard ui.frame(WidgetInput(pointer: vec2(50, 150)), scrollerRoot)
    # smooth: not teleported - the spring is still gliding (clock frozen)
    check rt.scrollMetrics(widgetId("page")).offset < 96
    check rt.scrollTargetOf(widgetId("page")) == 96
    discard ui.settlePageScroll(96)
    check scrollPageRuns == runsBefore
    check rt.scrollMetrics(widgetId("page")).offset == 96
    check widgetBounds(widgetId("page/e")).get == rect(0, 304, 387, 100)
    check occluded(widgetId("page/e"), vec2(50, 350))
    discard ui.frame(rect(0, 0, 400, 200), scrollerRoot)
    discard ui.frame(rect(0, 0, 400, 200), scrollerRoot)
    check rt.scrollMetrics(widgetId("page")).page == 200

  test "filling and windowed views follow the same scroll trajectory":
    clockNs = Second
    var filling = fresh()
    var windowed = fresh()
    var position: ScrollPosition
    let items = newSeqWith(20, "Item")
    proc filledPage(): WidgetNode =
      region(widgetId("matching-scroll")):
        currentUi().gui.build:
          column(grow = 1, overflowY = OverflowMode.Auto):
            fixed("matching-scroll/content", 280, 600)
    proc windowedPage(): WidgetNode =
      ScrollPanel("matching-list", items, position, visible = 10)
    discard filling.frame(filledPage)
    discard windowed.frame(windowedPage)
    for i in 0 .. 150:
      clockNs += 16_666_667
      let wheel = case i
        of 0: 2'f32
        of 6: -2'f32
        of 50: -8'f32
        else: 0'f32
      let input = WidgetInput(pointer: vec2(50, 150), wheel: vec2(0, wheel))
      discard filling.frame(input, filledPage)
      discard windowed.frame(input, windowedPage)
      check filling.gui.runtime.scrollMetrics(widgetId("matching-scroll")).offset ==
        position.shownOffset
    check position.shownOffset == 300

  test "overflow-y hidden scrolls without a bar":
    var ui = fresh()
    scrollMode = OverflowMode.Hidden
    scrollPageRuns = 0
    discard ui.frame(scrollerRoot)
    discard ui.frame(scrollerRoot)
    discard ui.frame(scrollerRoot)
    check rt.scrollMetrics(widgetId("page")).content == 500
    discard ui.frame(WidgetInput(pointer: vec2(50, 150), wheel: vec2(0, -2)),
      scrollerRoot)
    discard ui.frame(WidgetInput(pointer: vec2(50, 150)), scrollerRoot)
    discard ui.settlePageScroll(96)
    check rt.scrollMetrics(widgetId("page")).offset == 96

  test "overflow-y clip neither scrolls nor shows a bar":
    var ui = fresh()
    scrollMode = OverflowMode.Clip
    scrollPageRuns = 0
    discard ui.frame(scrollerRoot)
    discard ui.frame(scrollerRoot)
    discard ui.frame(WidgetInput(pointer: vec2(50, 150), wheel: vec2(0, -2)),
      scrollerRoot)
    discard ui.frame(WidgetInput(pointer: vec2(50, 150)), scrollerRoot)
    let metrics = rt.scrollMetrics(widgetId("page"))
    check metrics.content == 0
    check metrics.page == 0
    check widgetBounds(widgetId("page/e")).get == rect(0, 400, 400, 100)
    check occluded(widgetId("page/e"), vec2(50, 350))

  test "wheel past the top tugs out and springs back to exactly 0":
    var ui = fresh()
    scrollMode = OverflowMode.Auto
    discard ui.frame(scrollerRoot)
    discard ui.frame(scrollerRoot)
    discard ui.frame(WidgetInput(pointer: vec2(50, 150), wheel: vec2(0, 3)),
      scrollerRoot)
    check rt.scrollTargetOf(widgetId("page")) == 0
    var deepest = 0'f32
    for _ in 0 ..< 180:
      clockNs += 16_666_667
      discard ui.frame(scrollerRoot)
      deepest = min(deepest, rt.scrollMetrics(widgetId("page")).offset)
    check deepest < -8'f32 and deepest > -160'f32 # a tug, not a fling
    check rt.scrollMetrics(widgetId("page")).offset == 0

  test "wheel past the bottom tugs out and springs back to the limit":
    var ui = fresh()
    scrollMode = OverflowMode.Auto
    discard ui.frame(scrollerRoot)
    discard ui.frame(scrollerRoot)
    discard ui.frame(WidgetInput(pointer: vec2(50, 150), wheel: vec2(0, -10)),
      scrollerRoot)
    check rt.scrollTargetOf(widgetId("page")) == 200
    var furthest = 0'f32
    for _ in 0 ..< 180:
      clockNs += 16_666_667
      discard ui.frame(scrollerRoot)
      furthest = max(furthest, rt.scrollMetrics(widgetId("page")).offset)
    check furthest > 208'f32 and furthest < 400'f32
    check rt.scrollMetrics(widgetId("page")).offset == 200

  test "the fill bar drag tracks the pointer instantly (no glide)":
    var ui = fresh()
    scrollMode = OverflowMode.Auto
    discard ui.frame(scrollerRoot)
    discard ui.frame(scrollerRoot)
    discard rt.takeDamage(View)
    let grab = vec2(395, 290)
    discard ui.frame(WidgetInput(pointer: grab, pressed: some(grab), held: true),
      scrollerRoot)
    check rt.takeDamage(View).rects.anyIt(it.contains(grab))
    let mid = vec2(395, 150)
    discard ui.frame(WidgetInput(pointer: mid, held: true), scrollerRoot)
    check abs(rt.scrollMetrics(widgetId("page")).offset - 100) < 0.01
    check rt.takeDamage(View).rects.anyIt(it.contains(mid))
    discard ui.frame(WidgetInput(pointer: mid), scrollerRoot)
    check abs(rt.scrollMetrics(widgetId("page")).offset - 100) < 0.01

var modalShown = false

proc scrollerWithModal(): WidgetNode =
  result = scrollerRoot()
  if modalShown:
    discard Modal( "page/modal", "Title", [Label(  "Body")],
                  [Button(widgetId("page/modal/ok"), "OK")])

suite "modal wheel masking":
  setup:
    clockNs = 0
    modalShown = false

  test "a modal masks the wheel from the filling scroller behind it":
    var ui = fresh()
    scrollMode = OverflowMode.Auto
    scrollPageRuns = 0
    modalShown = true
    discard ui.frame(scrollerWithModal)
    discard ui.frame(scrollerWithModal)
    check ui.gui.modalOpen()
    discard ui.frame(WidgetInput(pointer: vec2(50, 150), wheel: vec2(0, -2)),
      scrollerWithModal)
    discard ui.frame(scrollerWithModal)
    check rt.scrollMetrics(widgetId("page")).offset == 0
    modalShown = false
    discard ui.frame(scrollerWithModal)
    discard ui.frame(WidgetInput(pointer: vec2(50, 150), wheel: vec2(0, -2)),
      scrollerWithModal)
    discard ui.frame(scrollerWithModal)
    discard ui.settlePageScroll(96)
    check rt.scrollMetrics(widgetId("page")).offset == 96

type
  Spec = ref object
    id: int
    isBox: bool
    horizontal: bool
    width, height: Length
    grow, shrink: float32
    limits: SizeLimits
    gap: float32
    padding: Insets
    justify: Justify
    align: Align
    wrap: bool
    children: seq[Spec]

var nextSpec = 0

proc randomLength(r: var Rand; boxy: bool): Length =
  case r.rand(5)
  of 0: px(0)
  of 1: px(r.rand(10 .. 120).float32)
  of 2: pt(r.rand(1 .. 4).float32)
  of 3: viewportFraction(r.rand(1 .. 4).float32 / 10)
  of 4: containerFraction(r.rand(1 .. 6).float32 / 10)
  else: px(r.rand(5 .. 60).float32)

proc randomSpec(r: var Rand; depth: int): Spec =
  inc nextSpec
  result = Spec(id: nextSpec, isBox: depth == 0 or r.rand(3) == 0,
    horizontal: r.rand(1) == 0, shrink: 1)
  result.width = r.randomLength(result.isBox)
  result.height = r.randomLength(result.isBox)
  if r.rand(2) == 0: result.grow = r.rand(1 .. 3).float32
  if r.rand(4) == 0: result.shrink = 0
  if r.rand(5) == 0: result.limits = SizeLimits(min: px(r.rand(0 .. 30).float32))
  result.wrap = depth > 0 and r.rand(1) == 0
  if not result.isBox:
    result.gap = r.rand(0 .. 8).float32
    if r.rand(1) == 0:
      result.padding = Insets(left: px(r.rand(0 .. 6)), top: px(r.rand(0 .. 6)),
        right: px(r.rand(0 .. 6)), bottom: px(r.rand(0 .. 6)))
    result.justify = Justify(r.rand(ord(high(Justify))))
    result.align = Align(r.rand(ord(high(Align))))
    for i in 0 .. r.rand(1 .. 3):
      result.children.add r.randomSpec(depth - 1)

proc plain(spec: Spec): WidgetNode =
  if spec.isBox:
    let id = widgetId("b" & $spec.id)
    return box(id, spec.width, spec.height, id).withSizing(spec.grow, spec.shrink, spec.limits)
  let children = spec.children.mapIt(plain(it))
  let node = if spec.horizontal:
               row(children, gap = px(spec.gap), padding = spec.padding,
                   justify = spec.justify, align = spec.align, width = spec.width,
                   height = spec.height)
             else:
               column(children, gap = px(spec.gap), padding = spec.padding,
                      justify = spec.justify, align = spec.align, width = spec.width,
                      height = spec.height)
  node.withSizing(spec.grow, spec.shrink, spec.limits)

proc wrapped(ui: var WidgetUi; spec: Spec): WidgetNode =
  if spec.isBox and not spec.wrap: return plain(spec)
  if spec.wrap:
    return region(widgetId("r" & $spec.id), onChange(), deps = spec.id):
      var inner = Spec()
      inner[] = spec[]
      inner.wrap = false
      ui.wrapped(inner)
  var children: seq[WidgetNode]
  for child in spec.children: children.add ui.wrapped(child)
  let node = if spec.horizontal:
               row(children, gap = px(spec.gap), padding = spec.padding,
                   justify = spec.justify, align = spec.align, width = spec.width,
                   height = spec.height)
             else:
               column(children, gap = px(spec.gap), padding = spec.padding,
                      justify = spec.justify, align = spec.align, width = spec.width,
                      height = spec.height)
  node.withSizing(spec.grow, spec.shrink, spec.limits)

suite "layout boundaries":
  test "regions lay out exactly like the inlined tree":
    var r = initRand(42)
    var checked = 0
    for trial in 0 ..< 300:
      let spec = r.randomSpec(3)
      spec.wrap = false
      let expected = layout(plain(spec), View)
      var ui = fresh()
      var active = spec
      proc page(): WidgetNode = ui.wrapped(active)
      for pass in 0 ..< 2:
        discard ui.frame(page)
        for placed in expected:
          let actual = widgetBounds(placed.id)
          check actual.isSome
          if actual.isSome:
            let a = actual.get
            let e = placed.bounds
            if abs(a.x - e.x) > 1e-3 or abs(a.y - e.y) > 1e-3 or
                abs(a.w - e.w) > 1e-3 or abs(a.h - e.h) > 1e-3:
              checkpoint "trial " & $trial & " pass " & $pass & " " &
                placed.id.widgetIdLabel & " expected " & $e & " got " & $a
              check false
            inc checked
    check checked > 1000

var showPopover = false

proc gpuScene(): WidgetNode =
  region(widgetId("scene"), onChange(), deps = 0):
    let still = island(widgetId("scene/still")):
      let node = fixed("scene/still/face", 120, 80)
      paint(node, PaintRoundedRect(roundedFill: color(0.2, 0.7, 0.3), radius: 9))
      paint(node, OutlineCircle(stroke: color(1, 1, 1), thickness: 3,
        area: insetArea(10, 10, 10, 10)))
      node
    let blink = island(widgetId("scene/blink"), every(initDuration(seconds = 1))):
      let node = fixed("scene/blink/face", 90, 60)
      paint(node, PaintEllipse(fill: tint, area: insetArea(4, 4, 4, 4)))
      node
    let hover = island(widgetId("scene/hover")):
      let node = fixed("scene/hover/face", 140, 50)
      let over = over(id(node), input.pointer)
      paint(node, PaintRoundedRect(roundedFill:
        if over: color(0.9, 0.5, 0.1) else: color(0.1, 0.3, 0.8), radius: 12))
      node
    let menu = island(widgetId("scene/menu"), every(initDuration(seconds = 1))):
      let anchor = fixed("scene/menu/anchor", 60, 30)
      paint(anchor, PaintRect(fill: color(0.5, 0.5, 0.5)))
      if showPopover:
        let item = fixed("scene/menu/item", 100, 40)
        paint(item, PaintRect(fill: color(0.9, 0.9, 0.2)))
        popover(widgetId("scene/menu/layer"), id(anchor), item)
      anchor
    column([row([still, blink], gap = 12'px, align = AlignStart), hover, menu],
           gap = 10'px, padding = 8'px, align = AlignStart, justify = SpaceBetween)

proc testDamageMatchesFullRepaint(transparent: bool) =
  doAssert initEllipseVideo(offscreen = true), $getError()
  defer: sdl3.quit()
  let artist = createArtist2D(nil)
  defer: artist.close()
  let damaged = artist.createCanvas(800, 600)
  let full = artist.createCanvas(800, 600)
  let background = if transparent: none(typeof(Transparent2D))
                   else: some(color(0.05, 0.06, 0.08))
  var ui = fresh()
  ui.theme = darkWidgets()
  ui.gui.runtime.canvasScale = 1
  clockNs = 0
  tint = color(1, 0, 0)
  proc stepAt(ui: var WidgetUi; viewport: bumpy.Rect;
              input: WidgetInput): tuple[painted: bool, same: bool] =
    ui.beginWidgets(viewport, viewport, input)
    let tree = currentUi().gui.build:
      gpuScene()
    artist.beginFrame()
    let painted = ui.gui.renderDamage(artist, damaged, tree, background)
    let logical = vec2(damaged.size.x / rt.canvasScale,
                       damaged.size.y / rt.canvasScale)
    artist.setTarget(full, some(background.get(Transparent2D)), some(logical))
    rt.replayAll(artist)
    artist.endFrame()
    let a = artist.readPixels(damaged)
    let b = artist.readPixels(full)
    var same = true
    let w = int(viewport.w * rt.canvasScale)
    let h = int(viewport.h * rt.canvasScale)
    for y in 0 ..< h:
      for x in 0 ..< w:
        if a[y * 800 + x] != b[y * 800 + x]: same = false
    (painted, same)
  proc step(ui: var WidgetUi; input: WidgetInput): tuple[painted: bool, same: bool] =
    ui.stepAt(View, input)
  var result = ui.step(idle())
  doAssert result.painted and result.same
  result = ui.step(idle())
  doAssert not result.painted and result.same
  clockNs = Second
  tint = color(0, 0.4, 1)
  result = ui.step(idle())
  doAssert result.painted and result.same
  let hoverFace = widgetBounds(widgetId("scene/hover/face")).get
  result = ui.step(at(hoverFace.x + 5, hoverFace.y + 5))
  doAssert result.painted and result.same, "hover"
  result = ui.step(at(390, 290))
  doAssert result.painted and result.same, "leave"
  showPopover = true
  clockNs = 2 * Second
  result = ui.step(at(390, 290))
  doAssert result.painted and result.same, "popover open"
  showPopover = false
  clockNs = 3 * Second
  result = ui.step(at(390, 290))
  doAssert result.painted and result.same, "popover close"
  result = ui.stepAt(rect(0, 0, 460, 330), idle())
  doAssert result.painted and result.same, "viewport grow"
  result = ui.stepAt(rect(0, 0, 320, 240), idle())
  doAssert result.painted and result.same, "viewport shrink"
  result = ui.stepAt(View, idle())
  doAssert result.painted and result.same, "viewport grow back"
  echo "GPU damage repaint matches a full repaint"

if "--gpu" in commandLineParams():
  testDamageMatchesFullRepaint(transparent = false)
  testDamageMatchesFullRepaint(transparent = true)
