## Floated layers (popovers, menus, dialogs) and the widgets ported onto them.

import std/[options, tables, unittest]
import ellipse/ui/widgets

const view = rect(0, 0, 400, 300)

proc box(state: var LayoutState; name: string; w, h: float32): LayoutNode[string] =
  state.box(name, width = px(w), height = px(h), id = widgetId(name))

widget Stop(state: ptr LayoutState, width: float32) -> LayoutNode[string] {.Focusable.}:
  state[].box("stop", width = px(width), height = 20'px, id = id)

defineEvent NestedPing(value: int)

widget Toggle(ui: var WidgetUi, checked: var bool) -> WidgetNode {.Focusable, Interactive.}:
  emits Toggled
  if interaction.activated:
    checked = not checked
    emit Toggled(id: id, on: checked)
  ui.gui.build:
    box(id, id = id, width = 40'px, height = 20'px, shrink = 0):
      fill(ui.theme.panel)

proc shapeButton(ui: var WidgetUi; fired: var bool): WidgetNode =
  var hit = false
  result = Button(widgetId("shape/btn"), ui, "Go"):
    event Pressed:
      hit = true
  if hit: fired = true

suite "floated layers":
  test "an anchored layer sits under its anchor, outside the main flow":
    var state: LayoutState
    state.beginFrame(view)
    let tree = column([state.box("trigger", 80, 30), state.box("below", 80, 30)])
    let pop = LayerSpec[string](key: widgetId("pop"), panelId: widgetId("pop/panel"),
      node: state.box("item", 120, 60), anchor: widgetId("trigger"),
      point: AttachTopLeft, anchorPoint: AttachBottomLeft, offsetY: 4)
    let placed = state.resolve(tree, [pop])
    check placed[widgetId("below")].bounds == rect(0, 30, 400, 30)
    check placed[widgetId("item")].bounds == rect(0, 34, 120, 60)
    check state.widgetBounds(widgetId("pop/panel")).get == rect(0, 34, 120, 60)
    check state.layerOf(widgetId("item")) == 1
    check state.layerOf(widgetId("below")) == 0
    check state.occluded(widgetId("below"), 10, 40)
    check not state.occluded(widgetId("below"), 200, 40)
    check not state.occluded(widgetId("item"), 10, 40)

  test "a layer flips above its anchor when the window has no room below":
    var state: LayoutState
    state.beginFrame(view)
    let tree = column([state.box("top", 10, 260), state.box("trigger", 80, 30)])
    let pop = LayerSpec[string](key: widgetId("pop"), node: state.box("item", 120, 60),
      anchor: widgetId("trigger"), point: AttachTopLeft,
      anchorPoint: AttachBottomLeft, offsetY: 4)
    let placed = state.resolve(tree, [pop])
    check placed[widgetId("item")].bounds == rect(0, 260 - 4 - 60, 120, 60)

  test "a missing anchor drops its layer":
    var state: LayoutState
    state.beginFrame(view)
    let pop = LayerSpec[string](key: widgetId("pop"), node: state.box("item", 10, 10),
      anchor: widgetId("gone"))
    let placed = state.resolve(state.box("main", 10, 10), [pop])
    check widgetId("item") notin placed
    check state.layerCount == 0

  test "a modal layer covers everything beneath and keeps focus inside":
    var state: LayoutState
    let inside = widgetId("inside")
    let outside = widgetId("outside")
    proc frame(inputs: seq[FocusInput]) =
      state.beginFrame(view)
      state.applyFocusInput(inputs)
      let tree = ui(state):
        Stop(outside, addr state, 50)
      let content = ui(state):
        Stop(inside, addr state, 100)
      let dialog = LayerSpec[string](key: widgetId("dialog"), node: content,
        point: AttachCenter, anchorPoint: AttachCenter, modal: true)
      discard state.resolve(tree, [dialog])
    frame(@[])
    check state.occluded(outside, 390, 290)
    check state.topModalLayer == 1
    check state.widgetBounds(inside).get == rect(150, 140, 100, 20)
    frame(@[FocusNext])
    check state.focusedId == inside
    frame(@[FocusNext])
    check state.focusedId == inside

  test "layers paint after the main tree, their panel first":
    var state: LayoutState
    var queue: DrawQueue
    state.beginFrame(view)
    let item = state.box("item", 10, 10)
    queue.enqueue(item.id, PaintRect(fill: color(1, 0, 0)))
    let main = state.box("main", 10, 10)
    queue.enqueue(main.id, PaintRect(fill: color(0, 1, 0)))
    queue.enqueue(widgetId("pop/panel"), PaintRect(fill: color(0, 0, 1)))
    discard state.resolve(main, [LayerSpec[string](key: widgetId("pop"),
      panelId: widgetId("pop/panel"), node: item)])
    var order: seq[int]
    for index, bounds in queue.resolvedDraws(state): order.add index
    check order == @[1, 2, 0]


proc frame(ui: var WidgetUi; input: WidgetInput;
           body: proc (ui: var WidgetUi): WidgetNode): WidgetNode =
  ui.beginWidgets(view, view, input)
  result = ui.gui.build:
    body(ui)
  ui.gui.resolveOnly(result)

proc idle(): WidgetInput = WidgetInput(pointer: vec2(-1, -1))

proc clickAt(point: Vec2): WidgetInput =
  WidgetInput(pointer: point, pressed: some(point), held: true)

proc key(kind: KeyEventKind): WidgetInput =
  WidgetInput(pointer: vec2(-1, -1), keys: @[KeyEvent(kind: kind)])

proc centre(ui: WidgetUi; id: WidgetId): Vec2 =
  let b = ui.gui.widgetBounds(id).get
  vec2(b.x + b.w / 2, b.y + b.h / 2)

proc heldAt(point: Vec2): WidgetInput =
  WidgetInput(pointer: point, held: true)

proc upAt(point: Vec2): WidgetInput =
  WidgetInput(pointer: point, pointerReleased: some(point))

proc widgetSuite() =
  suite "ported popovers and dialogs":
    test "a menu floats its items, picks with the pointer and closes":
      var ui: WidgetUi
      var picked: seq[string]
      let body = proc (ui: var WidgetUi): WidgetNode =
        var menu: WidgetNode
        handleEvents:
          event MenuPicked(e):
            picked.add e.label
          menu = Menu(ui, "file", "File", ["New\tCtrl+N", "-", "Open"])
        column([menu, Label(ui, "content")])
      discard ui.frame(idle(), body)
      let contentBefore = ui.gui.widgetBounds(widgetId("file")).get
      discard ui.frame(clickAt(ui.centre(widgetId("file"))), body)
      discard ui.frame(idle(), body)
      check ui.popup == widgetId("file")
      check ui.gui.widgetBounds(widgetId("file")).get == contentBefore
      check ui.gui.layerOf(widgetId("file/2")) == 1
      discard ui.frame(clickAt(ui.centre(widgetId("file/2"))), body)
      check picked == @["Open"]
      check ui.popup == WidgetId()

    test "menus open, move and pick from the keyboard":
      var ui: WidgetUi
      var picked: seq[string]
      let body = proc (ui: var WidgetUi): WidgetNode =
        handleEvents:
          event MenuPicked(e):
            picked.add e.label
          result = MenuTree(ui, "edit", "Edit", [menuItem("Cut"), menuSeparator(),
            menuItem("Copy"), subMenu("More", [menuItem("Deep")])])
      discard ui.frame(idle(), body)
      discard ui.frame(clickAt(ui.centre(widgetId("edit"))), body)
      discard ui.frame(key(Down), body)
      discard ui.frame(key(Down), body)
      discard ui.frame(key(Enter), body)
      check picked == @["Copy"]
      check ui.popup == WidgetId()
      discard ui.frame(key(Down), body)
      check ui.popup == widgetId("edit")
      discard ui.frame(key(Escape), body)
      check ui.popup == WidgetId()

    test "a submenu opens on hover and its items pick":
      var ui: WidgetUi
      var picked: seq[string]
      let body = proc (ui: var WidgetUi): WidgetNode =
        handleEvents:
          event MenuPicked(e):
            picked.add e.label
          result = MenuTree(ui, "m", "M"):
            menuItem("A")
            subMenu("More"):
              menuItem("Deep")
      discard ui.frame(idle(), body)
      discard ui.frame(clickAt(ui.centre(widgetId("m"))), body)
      discard ui.frame(idle(), body)
      var hover = idle()
      hover.pointer = ui.centre(widgetId("m/1"))
      discard ui.frame(hover, body)
      discard ui.frame(hover, body)
      check ui.gui.layerOf(widgetId("m/1/0")) == 2
      discard ui.frame(clickAt(ui.centre(widgetId("m/1/0"))), body)
      check picked == @["Deep"]

    test "a combo box floats its options and a click outside closes them":
      var ui: WidgetUi
      var choice = -1
      let body = proc (ui: var WidgetUi): WidgetNode =
        column([ComboBox(widgetId("combo"), ui, "combo", ["One", "Two"], choice),
                Label(ui, "after")])
      discard ui.frame(idle(), body)
      discard ui.frame(clickAt(ui.centre(widgetId("combo"))), body)
      discard ui.frame(idle(), body)
      check ui.gui.layerOf(widgetId("combo/1")) == 1
      discard ui.frame(clickAt(ui.centre(widgetId("combo/1"))), body)
      check choice == 1
      discard ui.frame(clickAt(ui.centre(widgetId("combo"))), body)
      discard ui.frame(clickAt(vec2(390, 290)), body)
      check ui.popup == WidgetId()

    test "a modal blocks the app, and Escape or the backdrop dismiss it":
      var ui: WidgetUi
      var open = true
      var presses = 0
      var reasons: seq[string]
      let body = proc (ui: var WidgetUi): WidgetNode =
        handleEvents:
          event Pressed:
            inc presses
          result = Button(widgetId("app/button"), ui, "Under", width = 400'px, height = 300'px)
        if open:
          handleEvents:
            event DialogDismissed(e):
              reasons.add e.reason
            discard Modal(ui, "dialog", "Title",
                          footer = [Button(widgetId("dialog/ok"), ui, "OK")]):
              Label(ui, "Body")
      discard ui.frame(idle(), body)
      discard ui.frame(clickAt(vec2(5, 5)), body)
      check presses == 0
      check reasons == @["backdrop"]
      discard ui.frame(key(Escape), body)
      check reasons == @["backdrop", "escape"]
      discard ui.frame(clickAt(ui.centre(widgetId("dialog/ok"))), body)
      check reasons.len == 2
      open = false
      discard ui.frame(idle(), body)
      discard ui.frame(clickAt(vec2(5, 5)), body)
      check presses == 1

    test "a container block can hold layout DSL with a paint block":
      var ui: WidgetUi
      let body = proc (ui: var WidgetUi): WidgetNode =
        ui.gui.build:
          Section(ui, "Panel"):
            row(gap = 4'px):
              box(widgetId("panel/box"), id = widgetId("panel/box"),
                  width = 20'px, height = 10'px):
                fill(ui.theme.accent)
            Label(ui, "after")
      discard ui.frame(idle(), body)
      check ui.gui.widgetBounds(widgetId("panel/box")).isSome

    test "confirm and prompt answer through their callbacks":
      var ui: WidgetUi
      var answers: seq[string]
      let body = proc (ui: var WidgetUi): WidgetNode =
        discard PopupLayer(ui)
        Label(ui, "app")
      ui.confirm("Delete?", proc (yes: bool) = answers.add $yes)
      discard ui.frame(idle(), body)
      discard ui.frame(idle(), body)
      let key = "ellipse/message/1"
      discard ui.frame(clickAt(ui.centre(childId(key, "1"))), body)
      check answers == @["true"]
      check ui.messages.len == 0
      ui.prompt("Name?", (proc (text: string) = answers.add text), text = "ab")
      discard ui.frame(idle(), body)
      var typed = idle()
      typed.keys.add KeyEvent(kind: Text, text: "c")
      discard ui.frame(typed, body)
      discard ui.frame(key(Enter), body)
      check answers == @["true", "abc"]
      ui.confirm("Again?", proc (yes: bool) = answers.add $yes)
      discard ui.frame(idle(), body)
      discard ui.frame(key(Escape), body)
      check answers == @["true", "abc", "false"]

    test "toasts float and expire":
      var ui: WidgetUi
      let body = proc (ui: var WidgetUi): WidgetNode =
        discard PopupLayer(ui)
        Label(ui, "app")
      ui.toast("Saved", seconds = 0.0)
      ui.toast("Copied", seconds = 60)
      discard ui.frame(idle(), body)
      check ui.toasts.len == 1
      check ui.gui.layerOf(widgetId("ellipse/toast/0")) == 1


proc interactiveSuite() =
  suite "interactive widgets":
    test "standard events fire on interaction edges":
      var ui: WidgetUi
      var pressed, released, hoverEntered, hoverLeft = 0
      var focusGained, focusLost = 0
      var releasedHovered = false
      var lastPressedNow, lastActivated = false
      let id = widgetId("interactive/btn")
      let uiRef = addr ui
      let body = proc (ui: var WidgetUi): WidgetNode =
        let node = Button(id, ui, "Go", width = 80'px):
          event Pressed:
            inc pressed
            let snap = uiRef[].interactionOf(id)
            lastPressedNow = snap.pressedNow
            lastActivated = snap.activated
          event Released:
            inc released
            releasedHovered = uiRef[].interactionOf(id).hovered
          event HoverEntered:
            inc hoverEntered
          event HoverLeft:
            inc hoverLeft
          event FocusGained:
            inc focusGained
          event FocusLost:
            inc focusLost
        row([node], align = AlignStart)
      discard ui.frame(idle(), body)
      let c = ui.centre(id)
      let outside = vec2(390, 290)
      discard ui.frame(upAt(c), body)
      check released == 0
      discard ui.frame(heldAt(c), body)
      check hoverEntered == 1
      ui.gui.invalidateAll()
      discard ui.frame(heldAt(vec2(c.x + 1, c.y)), body)
      check hoverEntered == 1
      discard ui.frame(clickAt(c), body)
      check pressed == 1
      check lastPressedNow
      check lastActivated
      check focusGained == 1
      discard ui.frame(heldAt(c), body)
      ui.gui.invalidateAll()
      discard ui.frame(heldAt(c), body)
      check pressed == 1
      discard ui.frame(heldAt(outside), body)
      check hoverLeft == 1
      discard ui.frame(upAt(outside), body)
      check released == 1
      check not releasedHovered
      discard ui.frame(upAt(c), body)
      check released == 1
      check hoverEntered == 2
      discard ui.frame(clickAt(c), body)
      check pressed == 2
      discard ui.frame(upAt(c), body)
      check released == 2
      check releasedHovered
      discard ui.frame(key(Enter), body)
      check pressed == 3
      check released == 2
      check not lastPressedNow
      check lastActivated
      check hoverLeft == 2

    test "a disabled widget stays silent and re-fires hover when enabled":
      var ui: WidgetUi
      var pressed, released, hoverEntered = 0
      var enabled = false
      let id = widgetId("interactive/disabled")
      let body = proc (ui: var WidgetUi): WidgetNode =
        Button(id, ui, "Go", width = 80'px, enabled = enabled):
          event Pressed:
            inc pressed
          event Released:
            inc released
          event HoverEntered:
            inc hoverEntered
      discard ui.frame(idle(), body)
      let c = ui.centre(id)
      discard ui.frame(heldAt(c), body)
      discard ui.frame(clickAt(c), body)
      discard ui.frame(upAt(c), body)
      check pressed == 0
      check released == 0
      check hoverEntered == 0
      enabled = true
      ui.gui.invalidateAll()
      discard ui.frame(heldAt(c), body)
      check hoverEntered == 1
      discard ui.frame(clickAt(c), body)
      check pressed == 1

    test "tabbing in and out fires focus edges":
      var ui: WidgetUi
      var gainedA, lostA, gainedB, lostB = 0
      let idA = widgetId("interactive/a")
      let idB = widgetId("interactive/b")
      let body = proc (ui: var WidgetUi): WidgetNode =
        let a = Button(idA, ui, "A"):
          event FocusGained:
            inc gainedA
          event FocusLost:
            inc lostA
        let b = Button(idB, ui, "B"):
          event FocusGained:
            inc gainedB
          event FocusLost:
            inc lostB
        column([a, b])
      discard ui.frame(idle(), body)
      discard ui.frame(key(Tab), body)
      check gainedA == 1
      check lostA == 0
      discard ui.frame(key(Tab), body)
      check lostA == 1
      check gainedB == 1
      discard ui.frame(key(Tab), body)
      check gainedA == 2
      check lostB == 1

    test "a bubbled event reemits to an enclosing handler with its source":
      var ui: WidgetUi
      var inner, outer, nested = 0
      var seen, seenAfter: WidgetId
      var outerPressedNow = false
      var reemitFlag = false
      let id = widgetId("interactive/bubbled")
      let uiRef = addr ui
      let body = proc (ui: var WidgetUi): WidgetNode =
        handleEvents:
          event NestedPing(e):
            inc nested
          handleEvents:
            event Pressed:
              inc outer
              seen = eventSourceId()
              discard emit NestedPing(value: 1)
              seenAfter = eventSourceId()
              outerPressedNow = uiRef[].interactionOf(id).pressedNow
            result = Button(id, ui, "Go", width = 80'px):
              event Pressed:
                inc inner
                if reemitFlag: reemit
      discard ui.frame(idle(), body)
      let c = ui.centre(id)
      discard ui.frame(clickAt(c), body)
      check inner == 1
      check outer == 0
      check nested == 0
      discard ui.frame(upAt(c), body)
      reemitFlag = true
      discard ui.frame(clickAt(c), body)
      check inner == 2
      check outer == 1
      check nested == 1
      check seen == id
      check seenAfter == id
      check outerPressedNow

    test "trailing blocks work as gui.build children":
      var ui: WidgetUi
      var one, two = 0
      let idA = widgetId("shape/one")
      let idB = widgetId("shape/two")
      let body = proc (ui: var WidgetUi): WidgetNode =
        result = ui.gui.build:
          column:
            Button(idA, ui, "One"):
              event Pressed:
                inc one
            Button(idB, ui, "Two"):
              event Pressed:
                inc two
      discard ui.frame(idle(), body)
      discard ui.frame(clickAt(ui.centre(idA)), body)
      check one == 1
      check two == 0
      discard ui.frame(upAt(ui.centre(idA)), body)
      discard ui.frame(clickAt(ui.centre(idB)), body)
      check two == 1

    test "trailing blocks work in assignments, loops and plain calls":
      var ui: WidgetUi
      var picked = -1
      var fired, linkPressed = false
      let linkId = widgetId("shape/link")
      let body = proc (ui: var WidgetUi): WidgetNode =
        var nodes: seq[WidgetNode]
        for index in 0 ..< 3:
          let choice = index
          let node = Button(childId("shape/tabs", $index), ui, "T" & $index):
            event Pressed:
              picked = choice
          nodes.add node
        let link = TextLink(linkId, ui, "Link"):
          event Pressed:
            linkPressed = true
        nodes.add link
        nodes.add shapeButton(ui, fired)
        nodes.add Button(widgetId("shape/plain"), ui, "Plain")
        nodes.add Button(id = widgetId("shape/named"), ui = ui, label = "Named",
          width = 70'px)
        column(nodes, align = AlignStart)
      discard ui.frame(idle(), body)
      check ui.gui.widgetBounds(widgetId("shape/plain")).get.h == 36
      check ui.gui.widgetBounds(widgetId("shape/named")).get.w == 70
      discard ui.frame(clickAt(ui.centre(childId("shape/tabs", "1"))), body)
      check picked == 1
      discard ui.frame(upAt(ui.centre(childId("shape/tabs", "1"))), body)
      discard ui.frame(clickAt(ui.centre(linkId)), body)
      check linkPressed
      discard ui.frame(upAt(ui.centre(linkId)), body)
      discard ui.frame(clickAt(ui.centre(widgetId("shape/btn"))), body)
      check fired

    test "a widget with its own event keeps it alongside the standard set":
      var ui: WidgetUi
      var checked = false
      var toggles = 0
      var seenOn = false
      let id = widgetId("interactive/toggle")
      let body = proc (ui: var WidgetUi): WidgetNode =
        result = Toggle(id, ui, checked):
          event Toggled(e):
            inc toggles
            seenOn = e.on
      discard ui.frame(idle(), body)
      let c = ui.centre(id)
      discard ui.frame(clickAt(c), body)
      check checked
      check toggles == 1
      check seenOn
      discard ui.frame(upAt(c), body)
      discard ui.frame(clickAt(c), body)
      check not checked
      check toggles == 2
      check not seenOn

widgetSuite()
interactiveSuite()
