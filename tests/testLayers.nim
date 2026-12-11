## Floated layers (popovers, menus, dialogs) and the widgets ported onto them.

import std/[options, tables, unittest]
import ellipse/ui/widgets

const view = rect(0, 0, 400, 300)

proc box(state: var LayoutState; name: string; w, h: float32): LayoutNode[string] =
  state.box(name, width = px(w), height = px(h), id = widgetId(name))

widget focusable Stop(state: ptr LayoutState, width: float32) -> LayoutNode[string]:
  state[].box("stop", width = px(width), height = 20'px, id = id)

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
          result = MenuTree(ui, "m", "M", [menuItem("A"), subMenu("More", [menuItem("Deep")])])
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
            discard Modal(ui, "dialog", "Title", [Label(ui, "Body")],
                          [Button(widgetId("dialog/ok"), ui, "OK")])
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

widgetSuite()
