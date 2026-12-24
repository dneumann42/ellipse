import std/[options, tables, unittest]
import ellipse/ui/layouts

suite "UI layouts":
  test "root box fills the supplied bounds and preserves its widget":
    let widget = (kind: "button", label: "Apply")
    let bounds = rect(-5, 10, 30, 0)
    check box(widget, width = 100, height = 20).layout(bounds) ==
      @[PlacedBox[typeof(widget)](widget: widget, bounds: bounds)]
    check row[int]([]).layout(bounds).len == 0
    check column[int]([]).layout(bounds).len == 0

  test "nested rows and columns measure children and retain declaration order":
    let toolbar = row([
      box("button", width = 30, height = 12),
      box("label", width = 20, height = 8)
    ], gap = 4, padding = Insets(left: 2, top: 3, right: 6, bottom: 5),
      align = AlignCenter)
    let sidebar = column([
      box("first", width = 9, height = 7), box("second", width = 13, height = 6)
    ], gap = 3, padding = Insets(left: 1, top: 2, right: 4, bottom: 1))
    let screen = column([
      toolbar,
      row([sidebar, box("content", width = 10, height = 10)],
          gap = 2, align = AlignStart)
    ], gap = 5, padding = Insets(left: 7, top: 11))
    check screen.layout(rect(100, 200, 150, 90)) == @[
      PlacedBox[string](widget: "button", bounds: rect(109, 214, 30, 12)),
      PlacedBox[string](widget: "label", bounds: rect(143, 216, 20, 8)),
      PlacedBox[string](widget: "first", bounds: rect(108, 238, 13, 7)),
      PlacedBox[string](widget: "second", bounds: rect(108, 248, 13, 6)),
      PlacedBox[string](widget: "content", bounds: rect(127, 236, 10, 10))
    ]

  test "all justification modes preserve the fixed gap":
    let children = [box(1, width = 20), box(2, width = 20)]
    let bounds = rect(10, 20, 110, 30)
    for justify, expected in [
      (10'f32, 40'f32), (40'f32, 70'f32), (70'f32, 100'f32),
      (10'f32, 100'f32), (25'f32, 85'f32), (30'f32, 80'f32)
    ]:
      let placed = row(children, gap = 10, justify = Justify(justify)).layout(bounds)
      check placed[0].bounds == rect(expected[0], 20, 20, 30)
      check placed[1].bounds == rect(expected[1], 20, 20, 30)
    check row([children[0]], justify = SpaceBetween).layout(bounds)[0].bounds ==
      rect(10, 20, 20, 30)

  test "all cross alignments work in a column":
    let bounds = rect(10, 20, 50, 60)
    for align, expected in [
      (12'f32, 40'f32), (12'f32, 20'f32), (22'f32, 20'f32), (32'f32, 20'f32)
    ]:
      let placed = column([box(1, width = 20, height = 15)], align = Align(align),
        padding = Insets(left: 2, right: 8, top: 3)).layout(bounds)
      check placed[0].bounds == rect(expected[0], 23, expected[1], 15)

  test "growth redistributes at maximums and skips fixed boxes":
    let placed = row([
      box(1, width = 20).withSizing(grow = 1, limits = SizeLimits(max: 30)),
      box(2, width = 10),
      box(3, width = 20).withSizing(grow = 2),
      box(4, width = 20).withSizing(grow = 1)
    ], gap = 5).layout(rect(0, 0, 155, 10))
    check placed[0].bounds == rect(0, 0, 30, 10)
    check placed[1].bounds == rect(35, 0, 10, 10)
    check placed[2].bounds == rect(50, 0, 60, 10)
    check placed[3].bounds == rect(115, 0, 40, 10)

  test "shrink factors are weighted by basis and redistribute at minimums":
    let weighted = row([box(1, width = 80).withSizing(shrink = 0.5,
        limits = SizeLimits(min: px(0))),
      box(2, width = 40).withSizing(limits = SizeLimits(min: px(0))),
      box(3, width = 20).withSizing(shrink = 0)])
    let placed = weighted.layout(rect(0, 0, 100, 10))
    check placed[0].bounds == rect(0, 0, 60, 10)
    check placed[1].bounds == rect(60, 0, 20, 10)
    check placed[2].bounds == rect(80, 0, 20, 10)
    let bounded = column([box(1, height = 100).withSizing(limits = SizeLimits(min: 70)),
      box(2, height = 50).withSizing(limits = SizeLimits(min: px(0)))]).layout(
        rect(0, 0, 10, 90))
    check bounded[0].bounds == rect(0, 0, 10, 70)
    check bounded[1].bounds == rect(0, 70, 10, 20)

  test "limits can leave surplus or overflow and can size a container":
    let limited = row([box(1, width = 30).withSizing(grow = 1, limits = SizeLimits(max: 20))],
      justify = JustifyEnd)
    check limited.layout(rect(0, 0, 40, 10))[0].bounds == rect(20, 0, 20, 10)
    let overflow = row([box(1, width = 2).withSizing(limits = SizeLimits(min: 15)),
      box(2, width = 5).withSizing(shrink = 0)], gap = 4, justify = JustifyCenter)
    let placed = overflow.layout(rect(0, 0, 10, 10))
    check placed[0].bounds == rect(0, 0, 15, 10)
    check placed[1].bounds == rect(19, 0, 5, 10)
    let group = row([box(1, width = 10, height = 10)]).withSizing(grow = 1)
    let nested = column([group, box(2, height = 10)]).layout(rect(0, 0, 20, 40))
    check nested[0].bounds == rect(0, 0, 10, 30)
    check nested[1].bounds == rect(0, 30, 20, 10)

  test "padding can exhaust both axes and empty containers can take space":
    let empty = column[int]([], padding = Insets(left: 3, right: 4))
    let placed = row([empty, box(1, width = 12)], gap = 2,
      padding = Insets(left: 20, top: 30)).layout(rect(5, 7, 10, 10))
    check placed[0].bounds == rect(34, 37, 12, 0)

  test "invalid geometry and sizing raise ValueError":
    for bounds in [rect(0, 0, -1, 1), rect(0, 0, 1, Inf),
                   rect(NaN, 0, 1, 1), rect(0, Inf, 1, 1)]:
      expect ValueError:
        discard box(1).layout(bounds)
    expect ValueError:
      discard box(1, width = -1)
    expect ValueError:
      discard box(1, height = NaN)
    expect ValueError:
      discard box(1).withSizing(grow = Inf)
    expect ValueError:
      discard box(1).withSizing(shrink = -1)
    expect ValueError:
      discard box(1).withSizing(limits = SizeLimits(min: Inf))
    expect ValueError:
      discard box(1).withSizing(limits = SizeLimits(min: 2, max: 1))
    expect ValueError:
      discard box(1).withSizing(limits = SizeLimits(max: NaN))
    expect ValueError:
      discard row([box(1)], gap = -1).layout(rect(0, 0, 10, 10))
    for padding in [Insets(left: -1), Insets(top: NaN),
                    Insets(right: Inf), Insets(bottom: -1)]:
      expect ValueError:
        discard column([row[int]([], padding = padding)]).layout(rect(0, 0, 10, 10))

  test "nested measurements reject sizes outside the rectangle range":
    let large = 3.0e38'f32
    let wide = row([box(1, width = large), box(2, width = large)])
    expect ValueError:
      discard row([wide]).layout(rect(0, 0, 10, 10))
    expect ValueError:
      discard column([wide]).layout(rect(0, 0, 10, 10))

  test "the same tree resolves at exact, smaller, and larger sizes":
    let tree = row([box(1, width = 20).withSizing(grow = 1,
        limits = SizeLimits(min: px(0), max: 24)),
                    box(2, width = 10).withSizing(grow = 1,
        limits = SizeLimits(min: px(0), max: 12))],
                   justify = JustifyCenter)
    check tree.layout(rect(0, 0, 30, 8))[1].bounds == rect(20, 0, 10, 8)
    check tree.layout(rect(0, 0, 15, 8))[1].bounds == rect(10, 0, 5, 8)
    let larger = tree.layout(rect(0, 0, 51, 8))
    check larger[0].bounds == rect(7.5, 0, 24, 8)
    check larger[1].bounds == rect(31.5, 0, 12, 8)
    check tree.layout(rect(0, 0, 30, 8))[0].bounds == rect(0, 0, 20, 8)

  test "cross-axis alignment positions oversized children":
    let child = box(1, width = 12, height = 20)
    let bounds = rect(0, 0, 12, 10)
    check row([child], align = AlignCenter).layout(bounds)[0].bounds ==
      rect(0, -5, 12, 20)
    check row([child], align = AlignEnd).layout(bounds)[0].bounds ==
      rect(0, -10, 12, 20)

  test "wrapped row breaks into lines at definite width":
    let placed = row([
      box(1, width = 30, height = 10), box(2, width = 30, height = 10),
      box(3, width = 30, height = 10), box(4, width = 30, height = 10)],
      width = 100, wrap = true).layout(rect(0, 0, 200, 100))
    check placed[0].bounds == rect(0, 0, 30, 10)
    check placed[1].bounds == rect(30, 0, 30, 10)
    check placed[2].bounds == rect(60, 0, 30, 10)
    check placed[3].bounds == rect(0, 10, 30, 10)

  test "wrapped column breaks into columns at definite height":
    let placed = column([
      box(1, width = 10, height = 30), box(2, width = 10, height = 30),
      box(3, width = 10, height = 30), box(4, width = 10, height = 30)],
      height = 100, wrap = true).layout(rect(0, 0, 100, 200))
    check placed[0].bounds == rect(0, 0, 10, 30)
    check placed[3].bounds == rect(10, 0, 10, 30)

  test "wrap without definite main size stays single line":
    let placed = row([
      box(1, width = 30, height = 10), box(2, width = 30, height = 10),
      box(3, width = 30, height = 10), box(4, width = 30, height = 10)],
      wrap = true).layout(rect(0, 0, 200, 100))
    check placed[3].bounds == rect(90, 0, 30, 100)

suite "immediate-mode layouts":
  test "automatic IDs survive rebuilds and resizes, including loop call sites":
    proc build(state: var LayoutState; labels: openArray[string]):
        tuple[tree: LayoutNode[string], ids: seq[WidgetId]] =
      var children: seq[LayoutNode[string]]
      for label in labels:
        let child = state.box(label, width = 20, height = 8).withSizing(grow = 1)
        children.add child
        result.ids.add layouts.id(child)
      result.tree = row(children, gap = 4)
    var state: LayoutState
    state.beginFrame()
    check not state.layoutResolved
    let first = state.build(["one", "two"])
    check first.ids[0] != first.ids[1]
    check state.widgetBounds(first.ids[0]).isNone
    check state.widgetSize(first.ids[0]).get == (width: 20'f32, height: 8'f32)
    let initial = state.resolve(first.tree, rect(0, 0, 64, 16))
    check state.layoutResolved
    check initial[first.ids[1]].bounds == rect(34, 0, 30, 16)

    state.beginFrame()
    let second = state.build(["ONE", "TWO"])
    check second.ids == first.ids
    check state.widgetSize(second.ids[0]).get == (width: 30'f32, height: 16'f32)
    let unchanged = state.resolve(second.tree, rect(0, 0, 64, 16))
    check unchanged[second.ids[0]].widget == "ONE"
    check unchanged[second.ids[0]].bounds == initial[first.ids[0]].bounds
    let resized = state.resolve(second.tree, rect(0, 0, 84, 20))
    check resized[second.ids[1]].bounds == rect(44, 0, 40, 20)

    state.beginFrame()
    let third = state.build(["one"])
    discard state.resolve(third.tree, rect(0, 0, 84, 20))
    check state.widgetSize(first.ids[1]).isNone

  test "explicit IDs track reordered widgets and geometry changes":
    var state: LayoutState
    let back = widgetId("back")
    let next = widgetId("next")
    state.beginFrame()
    let first = state.box("Back", width = 20, height = 12, id = back)
    let second = state.box("Next", width = 40, height = 12, id = next)
    let bounds = rect(5, 7, 100, 20)
    discard state.resolve(row([first, second]), bounds)
    state.beginFrame()
    let wider = state.box("Back", width = 30, height = 12, id = back)
    check wider.preferredSize == (width: 30'f32, height: 12'f32)
    check state.widgetSize(back).get == (width: 20'f32, height: 20'f32)
    let reordered = state.resolve(row([second, wider], gap = 5), bounds)
    check reordered[next].bounds == rect(5, 7, 40, 20)
    check reordered[back].bounds == rect(50, 7, 30, 20)
    check state.widgetBounds(back).get == reordered[back].bounds

  test "nested changes update internal geometry when parent allocation is unchanged":
    var state: LayoutState
    let a = widgetId("a")
    let b = widgetId("b")
    let bounds = rect(0, 0, 100, 30)
    let first = row([box(1, width = 20, height = 10, id = a),
                     box(2, width = 30, height = 10, id = b)])
    discard state.resolve(column([first]), bounds)
    let changed = row([box(1, width = 30, height = 10, id = a),
                       box(2, width = 20, height = 10, id = b)])
    let placed = state.resolve(column([changed]), bounds)
    check placed[b].bounds == rect(30, 0, 20, 10)

  test "duplicate and missing IDs are rejected without replacing resolved bounds":
    var state: LayoutState
    let id = widgetId("button")
    let child = state.box(1, id = id)
    let bounds = rect(0, 0, 20, 30)
    discard state.resolve(child, bounds)
    expect ValueError:
      discard state.box(2, id = id)
    expect ValueError:
      discard state.resolve(row([child, child]), rect(0, 0, 100, 100))
    expect ValueError:
      discard state.resolve(box(2), rect(0, 0, 100, 100))
    check state.widgetBounds(id).get == bounds
    expect ValueError:
      discard widgetId("")
    expect ValueError:
      discard layouts.id(row([child]))
    expect ValueError:
      discard row([child]).preferredSize

suite "layout units and limits":
  test "nested fractions use the root viewport and font points use the default font size":
    let content = row([
      box(1, width = fraction(1, 2), height = pt(2)),
      box(2, width = pt(1), height = fraction(1, 3))
    ], gap = pt(0.5), align = AlignStart,
      padding = Insets(left: fraction(1, 10), top: pt(0.5)))
    let placed = column([content], padding = Insets(left: px(10), top: px(5)))
      .layout(rect(0, 0, 200, 90))
    check placed[0].bounds == rect(30, 13, 100, 32)
    check placed[1].bounds == rect(138, 13, 16, 30)
    let vertical = column([box(1, height = 10), box(2, height = 10)],
      gap = fraction(1, 3))
    check vertical.layout(rect(0, 0, 200, 90))[1].bounds == rect(0, 40, 200, 10)

  test "frame metrics make new widget sizes available before solving":
    var state: LayoutState
    let viewport = rect(5, 6, 240, 120)
    state.beginFrame(viewport, fontSize = 20)
    let widget = state.box(1, width = fraction(1, 3), height = pt(1.5))
    check state.widgetSize(layouts.id(widget)).get == (80'f32, 30'f32)
    check widget.preferredSize(viewport, fontSize = 20) == (80'f32, 30'f32)
    let tree = row([widget], align = AlignStart)
    check state.resolve(tree)[layouts.id(widget)].bounds == rect(5, 6, 80, 30)
    state.beginFrame(rect(5, 6, 300, 120), fontSize = 24)
    check state.resolve(tree)[layouts.id(widget)].bounds == rect(5, 6, 100, 36)

  test "mixed-unit size limits resolve along the parent's main axis":
    let horizontal = row([box(1, width = 10).withSizing(grow = 1,
      limits = SizeLimits(min: pt(2), max: fraction(1, 3))),
      box(2, width = 20).withSizing(grow = 1)])
    let placed = horizontal.layout(rect(0, 0, 120, 30), fontSize = 18)
    check placed[0].bounds == rect(0, 0, 40, 30)
    check placed[1].bounds == rect(40, 0, 80, 30)
    let vertical = column([box(1, height = 10).withSizing(
      limits = SizeLimits(min: fraction(1, 2)))])
    check vertical.layout(rect(0, 0, 130, 50))[0].bounds == rect(0, 0, 130, 25)
    expect ValueError:
      discard horizontal.layout(rect(0, 0, 90, 30), fontSize = 18)

  test "invalid unit arguments and font sizes are rejected":
    expect ValueError:
      discard fraction(1, 0)
    expect ValueError:
      discard fraction(-1, 3)
    expect ValueError:
      discard box(1, width = pt(-1))
    expect ValueError:
      discard row([box(1)]).layout(rect(0, 0, 100, 100), fontSize = NaN)

  test "weighted growth preserves small proportions in a large viewport":
    let placed = row([box(1).withSizing(grow = 1),
                      box(2).withSizing(grow = 1.0e9)]).layout(rect(0, 0, 1.0e9, 20))
    check abs(placed[0].bounds.w - 1) < 0.001
    check placed[1].bounds.w == 1.0e9'f32

  test "extreme weights still redistribute after clamping":
    let placed = row([box(1).withSizing(grow = 1, limits = SizeLimits(max: 8)),
                      box(2).withSizing(grow = 1.0e9, limits = SizeLimits(max: 10)),
                      box(3)]).layout(rect(0, 0, 16, 20))
    check placed[0].bounds == rect(0, 0, 6, 20)
    check placed[1].bounds == rect(6, 0, 10, 20)
    check placed[2].bounds == rect(16, 0, 0, 20)

  test "subpixel flex survives Kiwi's zero tolerance":
    let placed = row([box(1).withSizing(grow = 1),
                      box(2).withSizing(grow = 1)]).layout(rect(0, 0, 1.0e-9, 20))
    check placed[0].bounds.w == 5.0e-10'f32
    check placed[1].bounds.x == 5.0e-10'f32

  test "pixel and point literals support integer and decimal amounts":
    let children = [box(1, width = 80'px, height = 2'pt),
                    box(2, width = 12.5'px, height = 1.5'pt)]
    let placed = row(children, gap = 0.5'pt, align = AlignStart)
      .layout(rect(0, 0, 160, 60), fontSize = 20)
    check placed[0].bounds == rect(0, 0, 80, 40)
    check placed[1].bounds == rect(90, 0, 12.5, 30)

suite "declarative layouts":
  test "nested layout blocks accept units, sizing options, and existing nodes":
    let header = box("Header", height = 2'pt)
    let tree = ui:
      column(gap = 8'px):
        header
        row(gap = 8'px, grow = 1):
          box("Sidebar", width = fraction(1, 3), shrink = 0)
          box("Content", grow = 1, limits = SizeLimits(min: 80'px))
    let placed = tree.layout(rect(0, 0, 300, 160))
    check placed[0].bounds == rect(0, 0, 300, 32)
    check placed[1].bounds == rect(0, 40, 100, 120)
    check placed[2].bounds == rect(108, 40, 192, 120)

  test "dynamic blocks: for loops, insert, conditionals, statements":
    var names = @["a", "bb", "ccc"]
    let extra = box("extra", width = 5, height = 5)
    let tree = ui:
      column(gap = 2):
        box("head", width = 10, height = 10)
        for n in names:
          let w = float32(n.len) * 10
          box(n, width = w, height = 10)
        insert extra
        if names.len > 9:
          box("never", width = 1, height = 1)
    let placed = tree.layout(rect(0, 0, 100, 100))
    check placed.len == 5
    check placed[0].widget == "head"
    check placed[1].widget == "a"
    check placed[3].widget == "ccc"
    check placed[4].widget == "extra"
    ## bare variable-bound nodes insert as plain lines too
    let list = ui:
      row(gap = 1):
        box("x", width = 7, height = 7)
        extra
    check list.layout(rect(0, 0, 100, 100)).len == 2
  test "immediate blocks preserve explicit and automatic IDs":
    proc frame(state: var LayoutState; viewport: Rect):
        OrderedTable[WidgetId, PlacedBox[string]] =
      state.beginFrame(viewport)
      let tree = ui(state):
        row:
          box("Save", width = 80'px, id = widgetId("save"))
          box("Details", grow = 1)
      state.resolve(tree)
    var state: LayoutState
    let first = state.frame(rect(0, 0, 200, 30))
    let second = state.frame(rect(0, 0, 300, 30))
    check first[widgetId("save")].bounds == rect(0, 0, 80, 30)
    for id, item in first:
      if item.widget == "Details":
        check second[id].bounds == rect(80, 0, 220, 30)

  test "automatic identities use declaration sites within the block":
    proc build(state: var LayoutState; includeLeading: bool): LayoutNode[int] =
      if includeLeading:
        let extra = state.box(0)
        return ui(state):
          row:
            extra
            box(1)
      ui(state):
        row:
          box(1)
    var state: LayoutState
    let bounds = rect(0, 0, 100, 20)
    state.beginFrame(bounds)
    let first = state.resolve(state.build(true))
    state.beginFrame(bounds)
    let second = state.resolve(state.build(false))
    for id in second.keys:
      check not first.hasKey(id)

  test "multiple roots and children inside a box are rejected":
    static:
      doAssert not compiles(block:
        let invalid = ui:
          box(1)
          box(2)
        discard invalid)
      doAssert not compiles(block:
        let invalid = ui:
          box(1):
            box(2)
        discard invalid)

  test "containers declare their own size and the root honors it":
    let viewport = rect(0, 0, 400, 200)
    let panel = column([
      box("save", width = 60, height = 24),
      box("quit", width = 60, height = 24)
    ], gap = 8, width = 0.5'vh, height = 200'px)
    let placed = panel.layout(viewport)
    check placed[0].bounds == rect(0, 0, 200, 24)
    check placed[1].bounds == rect(0, 32, 200, 24)
    let sized = row([box("a", width = 100, height = 20)], width = 100'px, height = 2'pt)
      .layout(viewport)
    check sized[0].bounds == rect(0, 0, 100, 32)

  test "declared container sizes win over stretching in the parent":
    let placed = row([
      column([box("a", width = 10, height = 10)], width = 40'px),
      column([box("b", width = 10, height = 10)], height = 20'px)
    ], height = 50'px).layout(rect(0, 0, 200, 100))
    check placed[0].bounds == rect(0, 0, 40, 10)
    check placed[1].bounds == rect(40, 0, 10, 10)

  test "viewport literals resolve along their axis":
    let viewport = rect(10, 20, 300, 160)
    check box(1, width = 0.5'vw, height = 0.25'vh).preferredSize(viewport) ==
      (width: 150'f32, height: 40'f32)
    check box(2, width = 0.5'vw).preferredSize(viewport) ==
      (width: 150'f32, height: 0'f32)

  test "the DSL gives sized rows and columns indented children":
    let menu = ui:
      column(width = fraction(1, 2), height = 200'px):
        row(height = 30'px):
          box("start", grow = 1)
        box("quit", grow = 1)
    let placed = menu.layout(rect(0, 0, 640, 480))
    check placed[0].bounds == rect(0, 0, 320, 30)
    check placed[1].bounds == rect(0, 30, 320, 170)

  test "container fractions resolve against the parent's content box":
    let placed = column([
      box("start", width = 0.5'cw, height = 30'px),
      box("quit", width = 1.0'cw, height = 0.2'ch)
    ], width = 400'px, height = 200'px).layout(rect(0, 0, 1000, 800))
    check placed[0].bounds == rect(0, 0, 200, 30)
    check placed[1].bounds == rect(0, 30, 400, 40)

  test "a fraction on the root fills the root bounds":
    let placed = column([box("only", height = 10'px)],
      width = 0.5'cw, height = 200'px).layout(rect(0, 0, 1000, 800))
    check placed[0].bounds == rect(0, 0, 1000, 10)

  test "padding shorthands take lengths and CSS tuple forms":
    let viewport = rect(0, 0, 400, 200)
    let four = column([box("start", width = 1.0'cw, height = 48)],
      width = 200'px, height = 200'px,
      padding = (0'px, 10'px, 0'px, 10'px)).layout(viewport)
    check four[0].bounds == rect(10, 0, 200, 48)
    let two = column([box("mid", height = 10'px)],
      width = 200'px, height = 200'px,
      padding = (20'px, 5'px)).layout(viewport)
    check two[0].bounds == rect(5, 20, 200, 10)
    let one = row([box("dot", width = 8, height = 8)],
      width = 100'px, height = 50'px, padding = 4'pt).layout(viewport)
    check one[0].bounds == rect(64, 64, 8, 50)
    let rowFour = row([box("a", width = 0.5'cw, height = 8'px),
      box("b", width = 0.25'cw)],
      gap = 6'px, width = 200'px, height = 40'px,
      padding = (2'px, 10'px, 4'px, 10'px)).layout(viewport)
    check rowFour[0].bounds == rect(10, 2, 100, 40)
    check rowFour[1].bounds == rect(116, 2, 50, 40)
    check row([box("x", width = 8, height = 8)], padding = (0'px, 3'px)).layout(
      viewport)[0].bounds == rect(3, 0, 8, 200)

suite "automatic minimum size and overflow":
  test "visible-overflow items do not shrink below content":
    let placed = column([box(1, height = 100), box(2, height = 100),
      box(3, height = 10)]).layout(rect(0, 0, 10, 40))
    check placed[0].bounds == rect(0, 0, 10, 100)
    check placed[1].bounds == rect(0, 100, 10, 100)
    check placed[2].bounds == rect(0, 200, 10, 10)

  test "explicit min-height 0 restores shrinking below content":
    let placed = row([box(1, width = 80).withSizing(
        limits = SizeLimits(min: px(0))),
      box(2, width = 40).withSizing(limits = SizeLimits(min: px(0)))]).layout(
        rect(0, 0, 60, 10))
    check placed[0].bounds.w == 40
    check placed[1].bounds == rect(40, 0, 20, 10)

  test "a scroll container's automatic minimum is zero":
    let inner = column([box(1, height = 100), box(2, height = 100)],
      height = 50'px, overflowY = OverflowMode.Auto)
    let placed = column([inner, box(3, height = 10)]).layout(rect(0, 0, 10, 40))
    check placed[0].bounds.h == 100
    check placed[1].bounds.h == 100
    check placed[2].bounds.y < 50

  test "an explicitly sized container reserves its intrinsic size":
    let inner = column([box(1, height = 100), box(2, height = 100)],
      height = 50'px)
    let placed = column([inner, box(3, height = 10)]).layout(rect(0, 0, 10, 40))
    check placed[2].bounds.y == 200

  test "max size caps the automatic minimum":
    let placed = row([box(1, width = 100).withSizing(
      limits = SizeLimits(max: 40))]).layout(rect(0, 0, 20, 10))
    check placed[0].bounds == rect(0, 0, 40, 10)

  test "computed overflow turns a visible axis beside a scroller auto":
    check computedOverflow(OverflowMode.Visible, OverflowMode.Auto) == (x: OverflowMode.Auto, y: OverflowMode.Auto)
    check computedOverflow(OverflowMode.Auto, OverflowMode.Visible) == (x: OverflowMode.Auto, y: OverflowMode.Auto)
    check computedOverflow(OverflowMode.Clip, OverflowMode.Hidden) == (x: OverflowMode.Auto, y: OverflowMode.Hidden)
    check computedOverflow(OverflowMode.Visible, OverflowMode.Visible) ==
      (x: OverflowMode.Visible, y: OverflowMode.Visible)
    check computedOverflow(OverflowMode.Scroll, OverflowMode.Scroll) == (x: OverflowMode.Scroll, y: OverflowMode.Scroll)
