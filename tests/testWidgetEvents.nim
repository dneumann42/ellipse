import std/[tables, unittest]
import ellipse/ui/gui

defineEvent Ping(value: int)

# `handleEvents` used as a layout child/root must yield a layout node, and
# row/column blocks hold one expression per line. These used to reach the
# compiler as a generated block reported as 'has no type'; expandUi now
# rejects them at the offending line (see layouts.nim for the messages).
static:
  var layoutState: LayoutState
  doAssert not compiles(block:
    discard ui(layoutState):
      row:
        handleEvents:
          event Ping(e): discard
          result = box("x"))
  doAssert not compiles(block:
    discard ui(layoutState):
      row:
        handleEvents:
          event Ping(e): discard
          var node: LayoutNode[string]
          node = box("x"))
  doAssert not compiles(block:
    discard ui(layoutState):
      row:
        box("x")
        return)
  doAssert compiles(block:
    discard ui(layoutState):
      row:
        box("x")
        if true: discard)

widget Leaf(id: WidgetId, state: ptr LayoutState, fire: bool) -> LayoutNode[string]:
  emits Ping
  emits Miss()
  event Ping(e):
    inc e.value
    reemit
  if fire:
    doAssert emit Ping(value: 1)
    doAssert not emit Miss()
  result = state[].box("leaf", width = 20'px, height = 10'px, id = id)

widget Panel(body: proc(index: int): void) -> int:
  emits Translated(value: int)
  event Ping(e):
    emit Translated(value: e.value * 2)
  body(3)
  result = 7

widget FocusBox(state: ptr LayoutState, actions: ptr int) -> LayoutNode[string] {.Focusable.}:
  if keyActivated(id):
    inc actions[]
  result = state[].box("focus", width = 20'px, height = 10'px, id = id)

widget Stack(children: openArray[LayoutNode[string]], gap = 2'px) -> LayoutNode[string] {.Container.}:
  column(children, gap = gap)

proc runTests() =
  suite "widgets and layout events":
    test "slots, nested emits, stable keys, traces and completed logs":
      var state, other: LayoutState
      var total = 0
      let id = widgetId("leaf")
      setWidgetTrace(true)
      defer: setWidgetTrace(false)

      proc draw(fire: bool): WidgetKey =
        state.beginFrame(rect(0, 0, 100, 100))
        let tree = ui(state):
          handleEvents:
            event Translated(e):
              total += e.value
            var node: LayoutNode[string]
            let value = Panel:
              node = Leaf(id, addr state, fire)
              total += index
            doAssert value == 7
            node
        check eventDepth() == 0
        check state.resolve(tree)[id].bounds == rect(0, 0, 100, 100)
        let trace = state.widgetTrace()
        check trace.len == 3
        check trace[2].parent == 1
        check trace[2].elemStart == 0
        check trace[2].elemEnd == 1
        trace[2].key

      let key = draw(true)
      check total == 7
      let emitted = state.eventLog()
      check emitted.len == 3
      check emitted[0].name == "Translated"
      check emitted[1].source == key
      check emitted[1].handledBy.len == 2
      check emitted[1].consumed
      check emitted[2].path.len == 3
      check not emitted[2].consumed
      check other.eventLog().len == 0
      check draw(false) == key
      check state.eventLog().len == 0

    test "a Gui build bubbles to an enclosing handler and publishes its log":
      var gui: Gui
      var count = 0
      let id = widgetId("gui-box")
      gui.beginFrame(rect(0, 0, 40, 20))
      let tree = handleEvents:
        event Ping(e):
          count += e.value
        gui.build:
          handleEvents:
            event Ping(e):
              inc e.value
              reemit
            doAssert emit Ping(value: 3)
            box("widget", id = id)
      check gui.currentEventLog().len == 1
      check gui.eventLog().len == 0
      gui.render(default(Artist2D), tree)
      check count == 4
      check gui.eventLog()[0].handledBy.len == 2

    test "value slots also accept an explicit closure or their default":
      discard Panel()
      var index = 0
      discard Panel(body = proc(value: int) = index = value)
      check index == 3

    test "container widgets collect a trailing block or an explicit seq":
      var state: LayoutState
      let a = widgetId("container/a")
      let b = widgetId("container/b")
      state.beginFrame(rect(0, 0, 100, 100))
      let tree = ui(state):
        Stack(gap = 4'px):
          Leaf(a, addr state, false)
          Leaf(b, addr state, false)
      let placed = state.resolve(tree)
      check placed.len == 2
      check placed[a].bounds.y == 0'f32
      check placed[b].bounds.y == 14'f32
      state.beginFrame(rect(0, 0, 100, 100))
      let kids = @[Leaf(a, addr state, false), Leaf(b, addr state, false)]
      let explicit = ui(state):
        Stack(kids)
      let placedExplicit = state.resolve(explicit)
      check placedExplicit.len == 2
      check placedExplicit[b].bounds.y == 12'f32
      state.beginFrame(rect(0, 0, 100, 100))
      let empty = ui(state):
        Stack()
      check state.resolve(empty).len == 0

    test "handlers unwind on exceptions":
      expect ValueError:
        handleEvents:
          event Ping:
            discard
          raise newException(ValueError, "stop")
      check eventDepth() == 0

    test "eventSourceId names the emitting frame for a bubbled event":
      var state: LayoutState
      var seen: WidgetId
      let id = widgetId("leaf")
      state.beginFrame(rect(0, 0, 100, 100))
      let tree = handleEvents:
        event Ping(e):
          seen = eventSourceId()
        Leaf(id, addr state, true)
      discard state.resolve(tree)
      check seen == id

    test "statement handleEvents builds a node var for a layout child":
      var state: LayoutState
      var total = 0
      let id = widgetId("leaf")
      proc draw(): LayoutNode[string] =
        state.beginFrame(rect(0, 0, 100, 100))
        var picked = 0
        var node: LayoutNode[string]
        handleEvents:
          event Ping(e):
            picked = e.value
          node = Leaf(id, addr state, true)
        if picked > 0:
          total += picked
        result = ui(state):
          row:
            node
      let tree = draw()
      check total == 2
      check state.resolve(tree)[id].bounds == rect(0, 0, 20, 100)

    test "focus uses resolved layout and previous tab order":
      var state: LayoutState
      var firstActions, secondActions: int
      let first = widgetId("first")
      let second = widgetId("second")

      proc draw(inputs: seq[FocusInput]; click = false) =
        state.beginFrame(rect(0, 0, 100, 100))
        state.applyFocusInput(inputs)
        if click: state.focusPress(5, 5)
        let tree = ui(state):
          row:
            FocusBox(id = first, state = addr state, actions = addr firstActions)
            FocusBox(id = second, state = addr state, actions = addr secondActions, tabIndex = 1)
        discard state.resolve(tree)

      draw(@[])
      draw(@[FocusNext, FocusActivate])
      check secondActions == 1
      check firstActions == 0
      draw(@[], click = true)
      draw(@[FocusActivate])
      check firstActions == 1
      check secondActions == 1

runTests()
