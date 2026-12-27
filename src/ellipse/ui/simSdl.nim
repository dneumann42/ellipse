## SDL3-level input simulation for headless UI tests: builds real
## SDL_Event values and runs them through guiPlugin's shared
## applySdlEvent translation (the exact code the windowed pump uses),
## so a green headless test means the same input would work from a
## real user. UiSim alone fabricates WidgetInput directly and skips
## that translation layer.
##
##   let sdl = newSdlSim(newUiSim(draw))
##   discard sdl.click(widgetId("inc"))       ## down frame + up frame
##   discard sdl.clickFast(widgetId("inc"))   ## down+up in ONE frame
##   discard sdl.textInput("hello")
##   discard sdl.keyTap(SCANCODE_RETURN)

import std/[options, sets]
import sdl3
import ./testing
import ../guiPlugin
import ../drops

export drops

export testing
export sdl3

type
  SdlSim* = ref object
    sim*: UiSim
    input*: WidgetInput
    pending: seq[tuple[ev: Event, text: string]]
    windowId*: WindowID
    textScratch: string

proc newSdlSim*(sim: UiSim; windowId = WindowID(0)): SdlSim =
  SdlSim(sim: sim, input: WidgetInput(pointer: sim.pointer), windowId: windowId)

proc frame*(s: SdlSim): HashSet[string] =
  ## one app frame: clear edges (as guiPlugin update does), apply all
  ## queued SDL events through applySdlEvent, then build/resolve
  clearGuiEdges(s.input)
  for (queuedEv, text) in s.pending:
    var ev = queuedEv
    if ev.type == EVENT_TEXT_INPUT:
      s.textScratch = text
      ev.text.text = if text.len > 0:
        cast[cstring](unsafeAddr s.textScratch[0]) else: nil
    if ev.type == EVENT_DROP_FILE:
      queueDroppedFile(text, ev.drop.x, ev.drop.y)
      continue
    discard applySdlEvent(s.input, ev, s.windowId)
  s.pending.setLen(0)
  s.sim.pointer = s.input.pointer
  result = s.sim.frame(s.input)

proc settle*(s: SdlSim): HashSet[string] =
  result = s.sim.settle()

proc queueEvent(s: SdlSim; ev: Event) =
  s.pending.add (ev, "")

proc mouseEvent(s: SdlSim; kind: EventType; x, y: float32;
                button: uint8): Event =
  result.type = kind
  result.button.windowID = s.windowId
  result.button.button = button
  result.button.x = x
  result.button.y = y

proc mouseMove*(s: SdlSim; point: Vec2): HashSet[string] =
  var ev: Event
  ev.type = EVENT_MOUSE_MOTION
  ev.motion.windowID = s.windowId
  ev.motion.x = point.x
  ev.motion.y = point.y
  s.queueEvent(ev)
  result = s.frame()

proc mouseDown*(s: SdlSim; point: Vec2; button = BUTTON_LEFT): HashSet[string] =
  s.queueEvent(s.mouseEvent(EVENT_MOUSE_BUTTON_DOWN, point.x, point.y, uint8(button)))
  result = s.frame()

proc mouseUp*(s: SdlSim; point: Vec2; button = BUTTON_LEFT): HashSet[string] =
  s.queueEvent(s.mouseEvent(EVENT_MOUSE_BUTTON_UP, point.x, point.y, uint8(button)))
  result = s.frame()

proc penDown*(s: SdlSim; point: Vec2; timestamp = 0'u64): HashSet[string] =
  var ev: Event
  ev.type = EVENT_PEN_DOWN
  ev.ptouch.windowID = s.windowId
  ev.ptouch.timestamp = timestamp
  ev.ptouch.pen_state = PenInputFlags(PEN_INPUT_DOWN)
  ev.ptouch.x = point.x
  ev.ptouch.y = point.y
  ev.ptouch.down = true
  s.queueEvent(ev)
  result = s.frame()

proc penMotion*(s: SdlSim; point: Vec2; down = false; timestamp = 0'u64): HashSet[string] =
  var ev: Event
  ev.type = EVENT_PEN_MOTION
  ev.pmotion.windowID = s.windowId
  ev.pmotion.timestamp = timestamp
  if down: ev.pmotion.pen_state = PenInputFlags(PEN_INPUT_DOWN)
  ev.pmotion.x = point.x
  ev.pmotion.y = point.y
  s.queueEvent(ev)
  result = s.frame()

proc penAxis*(s: SdlSim; point: Vec2; axis: PenAxis; value: float32;
              timestamp = 0'u64): HashSet[string] =
  var ev: Event
  ev.type = EVENT_PEN_AXIS
  ev.paxis.windowID = s.windowId
  ev.paxis.timestamp = timestamp
  ev.paxis.x = point.x
  ev.paxis.y = point.y
  ev.paxis.axis = axis
  ev.paxis.value = value
  s.queueEvent(ev)
  result = s.frame()

proc penUp*(s: SdlSim; point: Vec2; timestamp = 0'u64): HashSet[string] =
  var ev: Event
  ev.type = EVENT_PEN_UP
  ev.ptouch.windowID = s.windowId
  ev.ptouch.timestamp = timestamp
  ev.ptouch.x = point.x
  ev.ptouch.y = point.y
  s.queueEvent(ev)
  result = s.frame()

proc pinch*(s: SdlSim; kind: EventType; scale: float32;
            timestamp = 0'u64): HashSet[string] =
  var ev: Event
  ev.type = kind
  ev.pinch.windowID = s.windowId
  ev.pinch.timestamp = timestamp
  ev.pinch.scale = scale
  s.queueEvent(ev)
  result = s.frame()

proc clickAt*(s: SdlSim; point: Vec2; button = BUTTON_LEFT): HashSet[string] =
  ## press frame (held) then release frame, like a human click
  result = s.mouseDown(point, button)
  for name in s.mouseUp(point, button): result.incl name
  for name in s.settle(): result.incl name

proc clickFast*(s: SdlSim; point: Vec2; button = BUTTON_LEFT): HashSet[string] =
  ## down+up delivered before a single frame (fast click / clustered
  ## events): both edges land in one WidgetInput
  s.queueEvent(s.mouseEvent(EVENT_MOUSE_BUTTON_DOWN, point.x, point.y, uint8(button)))
  s.queueEvent(s.mouseEvent(EVENT_MOUSE_BUTTON_UP, point.x, point.y, uint8(button)))
  result = s.frame()
  for name in s.settle(): result.incl name

proc click*(s: SdlSim; id: WidgetId; button = BUTTON_LEFT): HashSet[string] =
  let b = s.sim.bounds(id)
  result = s.clickAt(b.xy + b.wh * 0.5'f32, button)

proc clickFast*(s: SdlSim; id: WidgetId; button = BUTTON_LEFT): HashSet[string] =
  let b = s.sim.bounds(id)
  result = s.clickFast(b.xy + b.wh * 0.5'f32, button)

proc dragTo*(s: SdlSim; fromPoint, toPoint: Vec2; steps = 4): HashSet[string] =
  result = s.mouseMove(fromPoint)
  for name in s.mouseDown(fromPoint): result.incl name
  for i in 1 .. steps:
    let t = i.float32 / max(1, steps).float32
    let point = fromPoint + (toPoint - fromPoint) * t
    for name in s.mouseMove(point): result.incl name
  for name in s.mouseUp(toPoint): result.incl name
  for name in s.settle(): result.incl name

proc wheelAt*(s: SdlSim; point: Vec2; delta: Vec2): HashSet[string] =
  var ev: Event
  ev.type = EVENT_MOUSE_WHEEL
  ev.wheel.windowID = s.windowId
  ev.wheel.x = delta.x
  ev.wheel.y = delta.y
  ev.wheel.mouseX = point.x
  ev.wheel.mouseY = point.y
  s.queueEvent(ev)
  result = s.frame()
  for name in s.settle(): result.incl name

proc wheel*(s: SdlSim; delta: Vec2): HashSet[string] =
  result = s.wheelAt(s.sim.pointer, delta)

proc keyEvent(s: SdlSim; kind: EventType; scancode: Scancode;
              modifiers: Keymod): Event =
  result.type = kind
  result.key.windowID = s.windowId
  result.key.scancode = scancode
  result.key.mod = modifiers

proc keyDown*(s: SdlSim; scancode: Scancode;
              modifiers = Keymod(0)): HashSet[string] =
  s.queueEvent(s.keyEvent(EVENT_KEY_DOWN, scancode, modifiers))
  result = s.frame()

proc keyUp*(s: SdlSim; scancode: Scancode;
            modifiers = Keymod(0)): HashSet[string] =
  s.queueEvent(s.keyEvent(EVENT_KEY_UP, scancode, modifiers))
  result = s.frame()

proc keyTap*(s: SdlSim; scancode: Scancode;
             modifiers = Keymod(0)): HashSet[string] =
  result = s.keyDown(scancode, modifiers)
  for name in s.keyUp(scancode, modifiers): result.incl name
  for name in s.settle(): result.incl name

proc textInput*(s: SdlSim; text: string; perChar = true): HashSet[string] =
  if perChar:
    for c in text:
      var ev: Event
      ev.type = EVENT_TEXT_INPUT
      ev.text.windowID = s.windowId
      s.pending.add (ev, $c)
      for name in s.frame(): result.incl name
  else:
    var ev: Event
    ev.type = EVENT_TEXT_INPUT
    ev.text.windowID = s.windowId
    s.pending.add (ev, text)
    result = s.frame()
  for name in s.settle(): result.incl name

proc dropFiles*(s: SdlSim; paths: openArray[string]; at: Vec2): HashSet[string] =
  ## Inject one OS drag-and-drop of `paths` released at window point
  ## `at`: BEGIN, POSITION, one FILE per path, COMPLETE. Files land
  ## in the ellipse/drops queue for the app to drain; the returned
  ## frame is the app frame that dispatches the injected events.
  var ev: Event
  ev.type = EVENT_DROP_BEGIN
  ev.drop.windowID = s.windowId
  s.queueEvent(ev)
  ev.type = EVENT_DROP_POSITION
  ev.drop.windowID = s.windowId
  ev.drop.x = at.x
  ev.drop.y = at.y
  s.queueEvent(ev)
  for path in paths:
    ev.type = EVENT_DROP_FILE
    ev.drop.windowID = s.windowId
    ev.drop.x = at.x
    ev.drop.y = at.y
    s.pending.add (ev, path)
  ev.type = EVENT_DROP_COMPLETE
  ev.drop.windowID = s.windowId
  ev.drop.data = nil
  s.queueEvent(ev)
  result = s.frame()

proc focusLost*(s: SdlSim): HashSet[string] =
  var ev: Event
  ev.type = EVENT_WINDOW_FOCUS_LOST
  ev.window.windowID = s.windowId
  s.queueEvent(ev)
  result = s.frame()

proc resize*(s: SdlSim; w, h: float32): HashSet[string] =
  s.sim.viewport = rect(0'f32, 0'f32, w, h)
  s.sim.visible = rect(0'f32, 0'f32, w, h)
  var ev: Event
  ev.type = EVENT_WINDOW_RESIZED
  ev.window.windowID = s.windowId
  ev.window.data1 = int32(w)
  ev.window.data2 = int32(h)
  s.queueEvent(ev)
  result = s.frame()
