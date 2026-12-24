## Queries only valid between poll and present, after the widget call.

import std/[options]
import ./state
import ../../ui/widgets

proc ellipse_hovered*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    result = if h.ui.hovered(widgetId(cs(key))): 1 else: 0

proc ellipse_activated*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    result = if h.ui.activated(widgetId(cs(key))): 1 else: 0

proc ellipse_focused*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    result = if h.ui.gui.focusedId() == widgetId(cs(key)): 1 else: 0

proc ellipse_clicked*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    result = if h.ui.clicked(widgetId(cs(key))): 1 else: 0

proc ellipse_press_in*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    let p = h.ui.pressIn(widgetId(cs(key)))
    s.pressHas = p.isSome
    if p.isSome:
      s.pressX = p.get.x
      s.pressY = p.get.y
    result = if s.pressHas: 1 else: 0

proc ellipse_press_x*(app: pointer): cfloat {.exportc, dynlib.} =
  guarded(app):
    result = cfloat(stateOf(hostOf(app)).pressX)

proc ellipse_press_y*(app: pointer): cfloat {.exportc, dynlib.} =
  guarded(app):
    result = cfloat(stateOf(hostOf(app)).pressY)

proc ellipse_capture*(app: pointer; key: cstring) {.exportc, dynlib.} =
  guarded(app):
    hostOf(app).ui.capture(widgetId(cs(key)))

proc ellipse_capturing*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    let p = h.ui.capturing(widgetId(cs(key)))
    s.captureHas = p.isSome
    if p.isSome:
      s.captureX = p.get.x
      s.captureY = p.get.y
    result = if s.captureHas: 1 else: 0

proc ellipse_capture_x*(app: pointer): cfloat {.exportc, dynlib.} =
  guarded(app):
    result = cfloat(stateOf(hostOf(app)).captureX)

proc ellipse_capture_y*(app: pointer): cfloat {.exportc, dynlib.} =
  guarded(app):
    result = cfloat(stateOf(hostOf(app)).captureY)

proc ellipse_wheel_over*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    let w = h.ui.takeWheelOver(widgetId(cs(key)))
    s.wheelX = w.x
    s.wheelY = w.y
    result = 1

proc ellipse_wheel_x*(app: pointer): cfloat {.exportc, dynlib.} =
  guarded(app):
    result = cfloat(stateOf(hostOf(app)).wheelX)

proc ellipse_wheel_y*(app: pointer): cfloat {.exportc, dynlib.} =
  guarded(app):
    result = cfloat(stateOf(hostOf(app)).wheelY)

proc ellipse_pressed_button*(app: pointer): cint {.exportc, dynlib.} =
  ## 0 none, 1 left, 2 middle, 3 right, 4 other (this frame's press).
  guarded(app):
    result = cint(ord(hostOf(app).ui.input.pressedButton()))

proc ellipse_released_button*(app: pointer): cint {.exportc, dynlib.} =
  guarded(app):
    result = cint(ord(hostOf(app).ui.input.releasedButton()))

proc ellipse_pointer_held*(app: pointer): cint {.exportc, dynlib.} =
  guarded(app):
    result = if hostOf(app).ui.input.held(): 1 else: 0

proc ellipse_middle_held*(app: pointer): cint {.exportc, dynlib.} =
  guarded(app):
    result = if hostOf(app).ui.input.middleHeld(): 1 else: 0

proc ellipse_take_wheel*(app: pointer): cint {.exportc, dynlib.} =
  ## Wheel delta this frame; hit-test yourself via bounds.
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    let w = h.ui.input.wheel()
    s.wheelX = w.x
    s.wheelY = w.y
    result = 1

proc ellipse_pointer_x*(app: pointer): cfloat {.exportc, dynlib.} =
  guarded(app):
    result = cfloat(hostOf(app).ui.input.pointer().x)

proc ellipse_pointer_y*(app: pointer): cfloat {.exportc, dynlib.} =
  guarded(app):
    result = cfloat(hostOf(app).ui.input.pointer().y)

proc ellipse_key_pressed*(app: pointer; chord: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = if hostOf(app).ui.pressed(cs(chord)): 1 else: 0

proc ellipse_key_released*(app: pointer; chord: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = if hostOf(app).ui.released(cs(chord)): 1 else: 0

proc keyKindOf(name: string): KeyEventKind =
  case name
  of "Backspace": Backspace
  of "Delete": Delete
  of "Left": Left
  of "Right": Right
  of "Up": Up
  of "Down": Down
  of "Home": Home
  of "End": End
  of "Enter": Enter
  of "Escape": Escape
  of "PageUp": PageUp
  of "PageDown": PageDown
  of "Tab": Tab
  of "Insert": Insert
  of "F1": F1
  of "F2": F2
  of "F3": F3
  of "F4": F4
  of "F5": F5
  of "F6": F6
  of "F7": F7
  of "F8": F8
  of "F9": F9
  of "F10": F10
  of "F11": F11
  of "F12": F12
  else:
    raise newException(ValueError, "ellipse: unknown key name '" & name & "'")

proc ellipse_take_key*(app: pointer; name: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = if hostOf(app).ui.takeKey(keyKindOf(cs(name))): 1 else: 0

proc ellipse_focus_key*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    checkBuild(hostOf(app))
    setFocus(widgetId(cs(key)))
    result = 1

proc ellipse_widget_has_bounds*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = if hostOf(app).ui.gui.widgetBounds(widgetId(cs(key))).isSome: 1 else: 0

proc widgetBound(app: pointer; key: cstring; com: int): cfloat {.inline.} =
  guarded(app):
    let b = hostOf(app).ui.gui.widgetBounds(widgetId(cs(key)))
    if b.isSome:
      result = cfloat(case com
        of 0: b.get.x
        of 1: b.get.y
        of 2: b.get.w
        else: b.get.h)

proc ellipse_widget_x*(app: pointer; key: cstring): cfloat {.exportc, dynlib.} =
  widgetBound(app, key, 0)

proc ellipse_widget_y*(app: pointer; key: cstring): cfloat {.exportc, dynlib.} =
  widgetBound(app, key, 1)

proc ellipse_widget_w*(app: pointer; key: cstring): cfloat {.exportc, dynlib.} =
  widgetBound(app, key, 2)

proc ellipse_widget_h*(app: pointer; key: cstring): cfloat {.exportc, dynlib.} =
  widgetBound(app, key, 3)

proc simBase(h: OwlHost): WidgetInput =
  if h.simInputs.len > 0: h.simInputs[^1] else: WidgetInput()

proc ellipse_sim_pointer*(app: pointer; x: cfloat; y: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    var inp = h.simBase()
    inp.pointer = vec2(float32(x), float32(y))
    h.simInputs.add(inp)

proc ellipse_sim_press*(app: pointer; x: cfloat; y: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    var inp = h.simBase()
    let pt = vec2(float32(x), float32(y))
    inp.pointer = pt
    inp.held = true
    inp.pressed = some(pt)
    inp.pressedButton = PointerButton.Left
    h.simInputs.add(inp)

proc ellipse_sim_release*(app: pointer; x: cfloat; y: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    var inp = h.simBase()
    let pt = vec2(float32(x), float32(y))
    inp.pointer = pt
    inp.held = false
    inp.pointerReleased = some(pt)
    inp.releasedButton = PointerButton.Left
    h.simInputs.add(inp)

proc ellipse_sim_text*(app: pointer; text: cstring) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    var inp = h.simBase()
    inp.keys.add Text(text: cs(text))
    h.simInputs.add(inp)

proc ellipse_sim_key*(app: pointer; name: cstring) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    var inp = h.simBase()
    inp.keys.add fromKind(keyKindOf(cs(name)))
    h.simInputs.add(inp)

proc ellipse_sim_quit*(app: pointer) {.exportc, dynlib.} =
  guarded(app):
    hostOf(app).simQuit = true
