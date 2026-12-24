import std/[options, os, unittest]
import ellipse/ui/testing
import ellipse/ui/widgets

const SampleText = "# Title\n\n- first bullet point here\n- second **bold** point\n\nA paragraph that is long enough to wrap onto the next line when the width is only two hundred pixels wide.\n\n## Section\n\nShort."

suite "markdown and scrollView":
  test "markdown height matches the rendered height":
    let mdId = widgetId("test/md")
    let sim = newUiSim(proc(): WidgetNode =
      let mdNode = Markdown(SampleText, 200)
      currentUi().gui.build:
        Column:
          Column(id = mdId, width = px(200)):
            insert mdNode)
    discard sim.idle()
    let expected = markdownHeight(SampleText, 200, sim.ui.font)
    check abs(sim.bounds(mdId).h - expected) < 1'f32

  test "markdownNode builds without a region":
    let sim = newUiSim(proc(): WidgetNode =
      markdownNode("# Hi\n\n- one", 160))
    discard sim.idle()
    check true

  test "scrollView scrolls its content with the wheel":
    var position: ScrollPosition
    let viewId = childId("test/scroll", "viewport")
    let sim = newUiSim(proc(): WidgetNode =
      let content = proc(): WidgetNode =
        var cells: seq[WidgetNode]
        for i in 0 ..< 20:
          let cellId = widgetId("test/scroll/m" & $i)
          cells.add box(cellId, id = cellId, width = px(180), height = px(20))
        Column(cells, gap = 0'px, width = px(200), align = AlignStart)
      ScrollView(widgetId("test/scroll"), 200, 100, 400, position, content))
    discard sim.idle()
    discard sim.idle()
    let viewport = sim.bounds(viewId)
    let centre = viewport.xy + viewport.wh * 0.5'f32
    let before = sim.bounds(widgetId("test/scroll/m15")).y
    check before > viewport.y + viewport.h
    for i in 0 ..< 3:
      discard sim.frame(WidgetInput(pointer: centre, wheel: vec2(0, -4)))
    for i in 0 ..< 12:
      sleep(16)
      discard sim.idle()
    check position.offset > 0
    check sim.bounds(widgetId("test/scroll/m15")).y < viewport.y + viewport.h

  test "scrollView scrolls inside a modal":
    var position: ScrollPosition
    let viewId = childId("test/mscroll", "viewport")
    let sim = newUiSim(proc(): WidgetNode =
      let content = proc(): WidgetNode =
        var cells: seq[WidgetNode]
        for i in 0 ..< 20:
          let cellId = widgetId("test/mscroll/m" & $i)
          cells.add box(cellId, id = cellId, width = px(180), height = px(20))
        Column(cells, gap = 0'px, width = px(200), align = AlignStart)
      let scroller = ScrollView(widgetId("test/mscroll"), 200, 100, 400, position,
        content)
      discard Modal("test/modal", "Title", @[scroller], [], width = 300)
      currentUi().gui.build:
        box(widgetId("test/under"), id = widgetId("test/under"),
          width = px(50), height = px(20)))
    discard sim.idle()
    discard sim.idle()
    check sim.ui.gui.modalOpen()
    let viewport = sim.bounds(viewId)
    let centre = viewport.xy + viewport.wh * 0.5'f32
    for i in 0 ..< 3:
      discard sim.frame(WidgetInput(pointer: centre, wheel: vec2(0, -4)))
    for i in 0 ..< 12:
      sleep(16)
      discard sim.idle()
    check position.offset > 0
    check sim.bounds(widgetId("test/mscroll/m15")).y < viewport.y + viewport.h
suite "scrollView in hosted pane":
  test "wheel scrolls a ScrollView inside SceneCanvas":
    var position: ScrollPosition
    let viewId = childId("test/hosted", "viewport")
    let sim = newUiSim(proc(): WidgetNode =
      SceneCanvas(currentUi(), "test/hosted-pane", limits = SizeLimits(min: px(0)),
        backdrop = false, body =
          ScrollView(widgetId("test/hosted"), 300, 200,
            400, position, proc(): WidgetNode =
              var cells: seq[WidgetNode]
              for i in 0 ..< 20:
                let cellId = widgetId("test/hosted/m" & $i)
                cells.add box(cellId, id = cellId, width = px(280),
                  height = px(20))
              Column(cells, gap = 0'px, width = px(300),
                align = AlignStart))))
    discard sim.idle()
    discard sim.idle()
    let viewport = sim.bounds(viewId)
    let centre = viewport.xy + viewport.wh * 0.5'f32
    for i in 0 ..< 3:
      discard sim.frame(WidgetInput(pointer: centre, wheel: vec2(0, -4)))
    for i in 0 ..< 12:
      sleep(16)
      discard sim.idle()
    check position.offset > 0

widget HostedPane(id: WidgetId, position: var ScrollPosition) -> WidgetNode {.Region.}:
  ScrollView(id, 300, 200, 400, position, proc(): WidgetNode =
    var cells: seq[WidgetNode]
    for i in 0 ..< 20:
      let cellId = widgetId("test/hosted2/m" & $i)
      cells.add box(cellId, id = cellId, width = px(280), height = px(20))
    Column(cells, gap = 0'px, width = px(300), align = AlignStart))

suite "scrollView in nested hosted pane":
  test "wheel scrolls a ScrollView inside a region widget in SceneCanvas":
    var position: ScrollPosition
    let viewId = childId("test/hosted2", "viewport")
    let sim = newUiSim(proc(): WidgetNode =
      SceneCanvas(currentUi(), "test/hosted2-pane", limits = SizeLimits(min: px(0)),
        backdrop = false, body =
          HostedPane(widgetId("test/hosted2"), position)))
    discard sim.idle()
    discard sim.idle()
    let viewport = sim.bounds(viewId)
    let centre = viewport.xy + viewport.wh * 0.5'f32
    for i in 0 ..< 3:
      discard sim.frame(WidgetInput(pointer: centre, wheel: vec2(0, -4)))
    for i in 0 ..< 12:
      sleep(16)
      discard sim.idle()
    check position.offset > 0
