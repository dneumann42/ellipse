import std/[unittest]
import sdl3
import ellipse/input/actions
import ellipse/input/sdlWidgetInput
import ellipse/ui/widgets/context

type
  TestAction* = enum
    TaJump, TaAttack, TaHeavy

  OtherAction* = enum
    OaConfirm, OaCancel

defineActions(TestAction)
defineActions(OtherAction)

proc setupBindings() =
  resetActions(TestAction)
  resetActions(OtherAction)
  bindAction(TaJump, [Z, Space])
  bindAction(TaAttack, [X])
  bindAction(TaHeavy, [Y])
  bindAction(OaConfirm, [X])

suite "application actions":
  test "key transitions queryable immediately via enum":
    setupBindings()
    handleActionKey(Z, true)
    check TaJump.pressed
    check TaJump.down
    check not TaJump.released
    check not TaAttack.pressed
    handleActionKey(Z, true, repeat = true)
    check TaJump.pressed
    consumeActionEdges(TestAction)
    check not TaJump.pressed
    check TaJump.down
    handleActionKey(Z, false)
    check TaJump.released
    check not TaJump.down

  test "one key drives actions across enums independently":
    setupBindings()
    handleActionKey(X, true)
    check TaAttack.pressed
    check OaConfirm.pressed
    check not TaJump.pressed

  test "rebind replaces bindings":
    setupBindings()
    bindAction(TaJump, [Space])
    handleActionKey(Z, true)
    check not TaJump.pressed
    handleActionKey(Space, true)
    check TaJump.pressed
    clearActionBinding(TaJump)
    consumeActionEdges(TestAction)
    handleActionKey(Space, false)
    handleActionKey(Space, true)
    check not TaJump.pressed

  test "edges expire after ttl frames, down survives":
    setupBindings()
    handleActionKey(Z, true)
    check TaJump.pressed
    for _ in 0 ..< ActionEdgeTtlFrames + 1:
      beginActionFrame()
    check not TaJump.pressed
    check TaJump.down

  test "bindings export/import roundtrip":
    setupBindings()
    let exported = exportActionBindings("TestAction")
    clearActionBinding(TaJump)
    importActionBindings("TestAction", exported)
    handleActionKey(Z, true)
    check TaJump.pressed

  test "SDL event handler updates actions same event":
    setupBindings()
    var input: WidgetInput
    var ev: Event
    ev.type = EVENT_KEY_DOWN
    ev.key.windowID = WindowID(7)
    ev.key.scancode = SCANCODE_Z
    ev.key.repeat = false
    discard applySdlEvent(input, ev, WindowID(7))
    check TaJump.pressed
    check TaJump.down
    consumeActionEdges(TestAction)
    ev.key.repeat = true
    discard applySdlEvent(input, ev, WindowID(7))
    check not TaJump.pressed
    ev.type = EVENT_KEY_UP
    ev.key.repeat = false
    discard applySdlEvent(input, ev, WindowID(7))
    check TaJump.released
    check not TaJump.down

  test "mouse button drives action; two sources aggregate":
    setupBindings()
    bindAction(TaJump, Z, MouseRight)
    handleActionKey(Z, true)
    check TaJump.pressed
    check TaJump.down
    consumeActionEdges(TestAction)
    handleActionMouse(MouseRight, true)
    check TaJump.down
    handleActionKey(Z, false)
    check TaJump.down
    check not TaJump.released
    handleActionMouse(MouseRight, false)
    check TaJump.released
    check not TaJump.down

  test "gamepad button per device; axis digital; removal releases":
    setupBindings()
    bindAction(TaJump, PadSouth)
    bindAction(TaAttack, (PadAxisLeftX, -1))
    handleActionPadButton(PadSouth, true, 11)
    check TaJump.pressed
    handleActionPadButton(PadSouth, false, 22)
    check TaJump.down
    handleActionPadButton(PadSouth, false, 11)
    check TaJump.released
    handleActionPadAxis(PadAxisLeftX, -20000, 11)
    check TaAttack.pressed
    check TaAttack.down
    handleActionPadAxis(PadAxisLeftX, -1000, 11)
    check TaAttack.released
    check not TaAttack.down
    handleActionPadButton(PadSouth, true, 33)
    consumeActionEdges(TestAction)
    handlePadRemoved(33)
    check TaJump.released
    check not TaJump.down

  test "SDL mouse and gamepad events update actions":
    setupBindings()
    bindAction(TaJump, MouseRight)
    bindAction(TaAttack, PadWest)
    var input: WidgetInput
    var ev: Event
    ev.type = EVENT_MOUSE_BUTTON_DOWN
    ev.button.windowID = WindowID(7)
    ev.button.button = BUTTON_RIGHT
    discard applySdlEvent(input, ev, WindowID(7))
    check TaJump.pressed
    ev.type = EVENT_GAMEPAD_BUTTON_DOWN
    ev.gbutton.which = JoystickID(11)
    ev.gbutton.button = 2
    ev.gbutton.down = true
    discard applySdlEvent(input, ev, WindowID(7))
    check TaAttack.pressed
