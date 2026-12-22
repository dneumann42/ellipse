import std/[math, options, unittest]
import sdl3
import ellipse/ui/widgets/context
import ellipse/input/sdlWidgetInput

const target = WindowID(7)

proc mouseDownEv(x, y: float32; ts: uint64): Event =
  result.type = EVENT_MOUSE_BUTTON_DOWN
  result.button.windowID = target
  result.button.button = BUTTON_LEFT
  result.button.timestamp = ts
  result.button.x = x
  result.button.y = y

proc mouseMotionEv(x, y: float32; ts: uint64): Event =
  result.type = EVENT_MOUSE_MOTION
  result.motion.windowID = target
  result.motion.timestamp = ts
  result.motion.x = x
  result.motion.y = y

proc mouseUpEv(x, y: float32; ts: uint64): Event =
  result.type = EVENT_MOUSE_BUTTON_UP
  result.button.windowID = target
  result.button.button = BUTTON_LEFT
  result.button.timestamp = ts
  result.button.x = x
  result.button.y = y

proc penAxisEv(x, y: float32; axis: PenAxis; value: float32; ts: uint64): Event =
  result.type = EVENT_PEN_AXIS
  result.paxis.windowID = target
  result.paxis.timestamp = ts
  result.paxis.x = x
  result.paxis.y = y
  result.paxis.axis = axis
  result.paxis.value = value

proc penDownEv(x, y: float32; ts: uint64): Event =
  result.type = EVENT_PEN_DOWN
  result.ptouch.windowID = target
  result.ptouch.timestamp = ts
  result.ptouch.pen_state = PenInputFlags(PEN_INPUT_DOWN)
  result.ptouch.x = x
  result.ptouch.y = y
  result.ptouch.down = true

proc penMotionEv(x, y: float32; ts: uint64): Event =
  result.type = EVENT_PEN_MOTION
  result.pmotion.windowID = target
  result.pmotion.timestamp = ts
  result.pmotion.pen_state = PenInputFlags(PEN_INPUT_DOWN)
  result.pmotion.x = x
  result.pmotion.y = y

proc penUpEv(x, y: float32; ts: uint64): Event =
  result.type = EVENT_PEN_UP
  result.ptouch.windowID = target
  result.ptouch.timestamp = ts
  result.ptouch.x = x
  result.ptouch.y = y

suite "tablet pointer translation":
  test "mouse keeps full pressure and zero tilt":
    var input: WidgetInput
    check applySdlEvent(input, mouseDownEv(10, 20, 100), target)
    check input.held
    check input.pressed.isSome
    check abs(input.pressure - 1.0'f32) < 0.001'f32
    check input.tiltX == 0
    check input.tiltY == 0
    check input.timestamp == 100'u64
    check applySdlEvent(input, mouseMotionEv(30, 40, 116), target)
    check abs(input.pressure - 1.0'f32) < 0.001'f32
    check input.timestamp == 116'u64
    check WidgetInput().pressure == 1.0'f32
    check applySdlEvent(input, mouseUpEv(30, 40, 132), target)
    check not input.held
    check input.pointerReleased.isSome

  test "pen axis events carry pressure and tilt":
    var input: WidgetInput
    check applySdlEvent(input, penAxisEv(5, 6, PEN_AXIS_PRESSURE, 0.4'f32, 200), target)
    check abs(input.pressure - 0.4'f32) < 0.001'f32
    check applySdlEvent(input, penAxisEv(5, 6, PEN_AXIS_XTILT, -0.5'f32, 216), target)
    check abs(input.tiltX + 0.5'f32) < 0.001'f32
    check applySdlEvent(input, penAxisEv(5, 6, PEN_AXIS_YTILT, 0.25'f32, 232), target)
    check abs(input.tiltY - 0.25'f32) < 0.001'f32
    check input.timestamp == 232'u64
    check applySdlEvent(input, penAxisEv(5, 6, PEN_AXIS_PRESSURE, 1.4'f32, 248), target)
    check abs(input.pressure - 1.0'f32) < 0.001'f32
    check applySdlEvent(input, penAxisEv(5, 6, PEN_AXIS_XTILT, -2.0'f32, 264), target)
    check abs(input.tiltX + 1.0'f32) < 0.001'f32

  test "pen down motion and up drive the pointer like a mouse press":
    var input: WidgetInput
    check applySdlEvent(input, penDownEv(10, 10, 300), target)
    check input.held
    check input.pressed.isSome
    check input.pressedButton == pbLeft
    check abs(input.pressure - 0.0'f32) < 0.001'f32 or input.pressure == 0
    check applySdlEvent(input, penAxisEv(20, 10, PEN_AXIS_PRESSURE, 0.7'f32, 316), target)
    check applySdlEvent(input, penMotionEv(20, 10, 316), target)
    check input.held
    check abs(input.pressure - 0.7'f32) < 0.001'f32
    check input.pointer == vec2(20, 10)
    check applySdlEvent(input, penUpEv(20, 10, 332), target)
    check not input.held
    check input.pointerReleased.isSome
    check input.timestamp == 332'u64

  test "events for other windows are ignored":
    var input: WidgetInput
    var ev = penAxisEv(5, 6, PEN_AXIS_PRESSURE, 0.4'f32, 200)
    ev.paxis.windowID = WindowID(99)
    check not applySdlEvent(input, ev, target)
    check input.pressure == 0

  test "pinch scale is carried and cleared with the frame edges":
    var input: WidgetInput
    discard applySdlEvent(input, penAxisEv(5, 6, PEN_AXIS_PRESSURE, 0.6'f32, 400), target)
    var ev: Event
    ev.type = EVENT_PINCH_UPDATE
    ev.pinch.windowID = target
    ev.pinch.timestamp = 416
    ev.pinch.scale = 1.5'f32
    check applySdlEvent(input, ev, target)
    check abs(input.pinchScale - 1.5'f32) < 0.001'f32
    check isPointerEvent(ev)
    clearGuiEdges(input)
    check input.pinchScale == 0
    check abs(input.pressure - 0.6'f32) < 0.001'f32
