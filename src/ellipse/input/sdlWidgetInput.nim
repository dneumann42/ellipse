import sdl3
import ./sdlKeyEvents
import ../ui/widgets/context

func isPointerEvent*(event: Event): bool =
  event.type in [EVENT_MOUSE_MOTION, EVENT_MOUSE_BUTTON_DOWN, EVENT_MOUSE_BUTTON_UP,
    EVENT_MOUSE_WHEEL, EVENT_WINDOW_MOUSE_ENTER, EVENT_WINDOW_MOUSE_LEAVE]

func isDisplayChange*(event: Event): bool =
  event.type in [EVENT_DISPLAY_ADDED, EVENT_DISPLAY_REMOVED, EVENT_DISPLAY_MOVED,
    EVENT_DISPLAY_ORIENTATION, EVENT_DISPLAY_DESKTOP_MODE_CHANGED,
    EVENT_DISPLAY_CONTENT_SCALE_CHANGED]

proc clearGuiEdges*(input: var WidgetInput) =
  input.pressed = none(Vec2)
  input.pointerReleased = none(Vec2)
  input.pressedButton = pbNone
  input.releasedButton = pbNone
  input.wheel = vec2(0, 0)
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
      return true
  of EVENT_MOUSE_BUTTON_DOWN, EVENT_MOUSE_BUTTON_UP:
    if event.button.windowID == target:
      let location = point(event.button.x, event.button.y)
      let button =
        if event.button.button == BUTTON_LEFT: pbLeft
        elif event.button.button == BUTTON_MIDDLE: pbMiddle
        elif event.button.button == BUTTON_RIGHT: pbRight
        else: pbOther
      input.pointer = location
      if event.type == EVENT_MOUSE_BUTTON_DOWN: input.pointerOutside = false
      if event.type == EVENT_MOUSE_BUTTON_DOWN:
        input.pressedButton = button
        if button == pbLeft:
          input.held = true
          input.pressed = some(location)
        elif button == pbMiddle:
          input.middleHeld = true
      else:
        input.releasedButton = button
        if button == pbLeft:
          input.held = false
          input.pointerReleased = some(location)
        elif button == pbMiddle:
          input.middleHeld = false
      return true
  of EVENT_MOUSE_WHEEL:
    if event.wheel.windowID == target:
      let direction = if event.wheel.direction == MOUSEWHEEL_FLIPPED: -1'f32 else: 1'f32
      input.pointer = point(event.wheel.mouse_x, event.wheel.mouse_y)
      input.pointerOutside = false
      input.wheel += vec2(event.wheel.x, event.wheel.y) * direction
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
        input.keys.add KeyEvent(kind: Text, text: text)
      return true
  of EVENT_KEY_DOWN:
    if event.key.windowID == target:
      let ev = keyEventFor(event.key.scancode, event.key.mod)
      if ev.kind != None:
        input.keys.add ev
      return true
  of EVENT_KEY_UP:
    if event.key.windowID == target:
      let ev = keyEventFor(event.key.scancode, event.key.mod)
      if ev.kind != None:
        input.released.add ev
      return true
  else: discard

