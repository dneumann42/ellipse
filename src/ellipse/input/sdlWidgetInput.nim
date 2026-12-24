import sdl3
import ./sdlKeyEvents
import ./actions
import ../ui/widgets/context

func isPointerEvent*(event: Event): bool =
  event.type in [EVENT_MOUSE_MOTION, EVENT_MOUSE_BUTTON_DOWN, EVENT_MOUSE_BUTTON_UP,
    EVENT_MOUSE_WHEEL, EVENT_WINDOW_MOUSE_ENTER, EVENT_WINDOW_MOUSE_LEAVE,
    EVENT_PEN_PROXIMITY_IN, EVENT_PEN_PROXIMITY_OUT, EVENT_PEN_DOWN, EVENT_PEN_UP,
    EVENT_PEN_BUTTON_DOWN, EVENT_PEN_BUTTON_UP, EVENT_PEN_MOTION, EVENT_PEN_AXIS,
    EVENT_PINCH_BEGIN, EVENT_PINCH_UPDATE, EVENT_PINCH_END]

func isDisplayChange*(event: Event): bool =
  event.type in [EVENT_DISPLAY_ADDED, EVENT_DISPLAY_REMOVED, EVENT_DISPLAY_MOVED,
    EVENT_DISPLAY_ORIENTATION, EVENT_DISPLAY_DESKTOP_MODE_CHANGED,
    EVENT_DISPLAY_CONTENT_SCALE_CHANGED]

proc clearGuiEdges*(input: var WidgetInput) =
  input.pressed = none(Vec2)
  input.pointerReleased = none(Vec2)
  input.pressedButton = PointerButton.None
  input.releasedButton = PointerButton.None
  input.wheel = vec2(0, 0)
  input.pinchScale = 0
  input.keys.setLen(0)
  input.released.setLen(0)

proc applySdlEvent*(input: var WidgetInput; event: Event; target: WindowID): bool =
  ## translate one SDL event into WidgetInput, exactly as the windowed
  ## pump path does; events for other windows are ignored. shared with
  ## the headless SDL simulator (ui/simSdl) so tests exercise this code
  template point(x, y: float32): Vec2 = vec2(x, y)
  case event.type
  of EVENT_WINDOW_MOUSE_ENTER:
    if event.window.windowID == target:
      var x, y: cfloat
      discard getMouseState(x, y)
      input.pointer = point(x, y)
      input.pointerOutside = false
      return true
  of EVENT_WINDOW_MOUSE_LEAVE:
    if event.window.windowID == target:
      input.pointerOutside = true
      return true
  of EVENT_MOUSE_MOTION:
    if event.motion.windowID == target:
      input.pointer = point(event.motion.x, event.motion.y)
      input.pointerOutside = false
      input.timestamp = event.motion.timestamp
      if input.held:
        input.pressure = 1.0'f32
        input.tiltX = 0
        input.tiltY = 0
      return true
  of EVENT_MOUSE_BUTTON_DOWN, EVENT_MOUSE_BUTTON_UP:
    if event.button.windowID == target:
      let location = point(event.button.x, event.button.y)
      let button =
        if event.button.button == BUTTON_LEFT: PointerButton.Left
        elif event.button.button == BUTTON_MIDDLE: PointerButton.Middle
        elif event.button.button == BUTTON_RIGHT: PointerButton.Right
        else: PointerButton.Other
      input.pointer = location
      input.timestamp = event.button.timestamp
      handleActionMouseSdl(event.button.button,
                           event.type == EVENT_MOUSE_BUTTON_DOWN)
      if event.type == EVENT_MOUSE_BUTTON_DOWN: input.pointerOutside = false
      if event.type == EVENT_MOUSE_BUTTON_DOWN:
        input.pressedButton = button
        if button == PointerButton.Left:
          input.held = true
          input.pressed = some(location)
          input.pressure = 1.0'f32
          input.tiltX = 0
          input.tiltY = 0
        elif button == PointerButton.Middle:
          input.middleHeld = true
      else:
        input.releasedButton = button
        if button == PointerButton.Left:
          input.held = false
          input.pointerReleased = some(location)
        elif button == PointerButton.Middle:
          input.middleHeld = false
      return true
  of EVENT_MOUSE_WHEEL:
    if event.wheel.windowID == target:
      let direction = if event.wheel.direction == MOUSEWHEEL_FLIPPED: -1'f32 else: 1'f32
      input.pointer = point(event.wheel.mouse_x, event.wheel.mouse_y)
      input.pointerOutside = false
      input.timestamp = event.wheel.timestamp
      input.wheel += vec2(event.wheel.x, event.wheel.y) * direction
      return true
  of EVENT_PEN_MOTION:
    if event.pmotion.windowID == target:
      input.pointer = point(event.pmotion.x, event.pmotion.y)
      input.pointerOutside = false
      input.timestamp = event.pmotion.timestamp
      if (event.pmotion.pen_state and PEN_INPUT_DOWN) != 0:
        input.held = true
      return true
  of EVENT_PEN_DOWN, EVENT_PEN_UP:
    if event.ptouch.windowID == target:
      let location = point(event.ptouch.x, event.ptouch.y)
      input.pointer = location
      input.pointerOutside = false
      input.timestamp = event.ptouch.timestamp
      if event.ptouch.down:
        input.held = true
        input.pressed = some(location)
        input.pressedButton = PointerButton.Left
      else:
        input.held = false
        input.pointerReleased = some(location)
        input.releasedButton = PointerButton.Left
      return true
  of EVENT_PEN_BUTTON_DOWN, EVENT_PEN_BUTTON_UP:
    if event.pbutton.windowID == target:
      input.pointer = point(event.pbutton.x, event.pbutton.y)
      input.pointerOutside = false
      input.timestamp = event.pbutton.timestamp
      return true
  of EVENT_PEN_AXIS:
    if event.paxis.windowID == target:
      input.pointer = point(event.paxis.x, event.paxis.y)
      input.pointerOutside = false
      input.timestamp = event.paxis.timestamp
      case event.paxis.axis
      of PEN_AXIS_PRESSURE:
        input.pressure = clamp(event.paxis.value, 0'f32, 1'f32)
      of PEN_AXIS_XTILT:
        input.tiltX = clamp(event.paxis.value, -1'f32, 1'f32)
      of PEN_AXIS_YTILT:
        input.tiltY = clamp(event.paxis.value, -1'f32, 1'f32)
      else: discard
      return true
  of EVENT_PEN_PROXIMITY_IN, EVENT_PEN_PROXIMITY_OUT:
    if event.pproximity.windowID == target:
      input.timestamp = event.pproximity.timestamp
      return true
  of EVENT_PINCH_BEGIN, EVENT_PINCH_UPDATE:
    if event.pinch.windowID == target:
      input.timestamp = event.pinch.timestamp
      input.pinchScale = event.pinch.scale
      return true
  of EVENT_PINCH_END:
    if event.pinch.windowID == target:
      input.timestamp = event.pinch.timestamp
      return true
  of EVENT_WINDOW_FOCUS_LOST:
    if event.window.windowID == target:
      input.held = false
      input.middleHeld = false
      return true
  of EVENT_TEXT_INPUT:
    if event.text.windowID == target and not event.text.text.isNil:
      let text = $event.text.text
      if text.len > 0:
        input.keys.add KeyEvent(Text(text: text))
      return true
  of EVENT_KEY_DOWN:
    if event.key.windowID == target:
      # Application actions update immediately in the event handler,
      # same frame, no UI routing offset (see input/actions.nim).
      let (actionKey, found) = keyOfScancode(event.key.scancode)
      if found:
        handleActionKey(actionKey, true, event.key.repeat)
      let ev = keyEventFor(event.key.scancode, event.key.mod)
      input.keys.add ev
      return true
  of EVENT_KEY_UP:
    if event.key.windowID == target:
      let (actionKey, found) = keyOfScancode(event.key.scancode)
      if found:
        handleActionKey(actionKey, false)
      let ev = keyEventFor(event.key.scancode, event.key.mod)
      input.released.add ev
      return true
  of EVENT_GAMEPAD_ADDED:
    handlePadAdded(int(event.gdevice.which))
    return true
  of EVENT_GAMEPAD_REMOVED:
    handlePadRemoved(int(event.gdevice.which))
    return true
  of EVENT_GAMEPAD_BUTTON_DOWN, EVENT_GAMEPAD_BUTTON_UP:
    handleActionPadButtonSdl(event.gbutton.button, event.gbutton.down,
                             int(event.gbutton.which))
    return true
  of EVENT_GAMEPAD_AXIS_MOTION:
    handleActionPadAxisSdl(event.gaxis.axis, event.gaxis.value,
                           int(event.gaxis.which))
    return true
  else: discard

