import std/options
import vmath
import ./protocol
import ../input/keyevents
import ../ui/widgets/context

proc keyToWire*(key: KeyEvent): KeyMsg =
  case key:
  of Letter(ch):
    result = Letter(shift: key.shift, ctrl: key.ctrl, alt: key.alt,
                    ch: int32(ch))
  of Text(text):
    result = Text(shift: key.shift, ctrl: key.ctrl, alt: key.alt,
                  text: text)
  else:
    result = protocol.fromKind(key.kindOf, shift = key.shift, ctrl = key.ctrl,
                      alt = key.alt)

proc inputToWire*(input: WidgetInput): InputMsg =
  result = InputMsg(
    pointerX: input.pointer.x, pointerY: input.pointer.y,
    pressedX: input.pressed.get(vec2(0, 0)).x,
    pressedY: input.pressed.get(vec2(0, 0)).y,
    hasPressed: input.pressed.isSome,
    releasedX: input.pointerReleased.get(vec2(0, 0)).x,
    releasedY: input.pointerReleased.get(vec2(0, 0)).y,
    hasReleased: input.pointerReleased.isSome,
    pressedButton: uint8(ord(input.pressedButton)),
    releasedButton: uint8(ord(input.releasedButton)),
    held: input.held, middleHeld: input.middleHeld,
    wheelX: input.wheel.x, wheelY: input.wheel.y,
    pressure: input.pressure, tiltX: input.tiltX, tiltY: input.tiltY,
    pinchScale: input.pinchScale, timestamp: input.timestamp)
  for key in input.keys: result.keys.add keyToWire(key)
  for key in input.released: result.released.add keyToWire(key)

proc keyFromWire(wire: KeyMsg): KeyEvent =
  case wire:
  of Letter(ch):
    result = Letter(shift: wire.shift, ctrl: wire.ctrl, alt: wire.alt,
                    ch: if ch >= 0 and ch <= 255: char(ch) else: '\0')
  of Text(text):
    result = Text(shift: wire.shift, ctrl: wire.ctrl, alt: wire.alt,
                  text: text)
  else:
    result = keyevents.fromKind(wire.kindOf, shift = wire.shift, ctrl = wire.ctrl,
                      alt = wire.alt)

proc buttonFromWire(wire: uint8): PointerButton {.inline.} =
  if wire <= uint8(ord(PointerButton.Other)): PointerButton(wire) else: PointerButton.None

proc mergeInput*(into: var WidgetInput; batch: InputMsg) =
  into.pointer = vec2(batch.pointerX, batch.pointerY)
  if batch.hasPressed:
    into.pressed = some(vec2(batch.pressedX, batch.pressedY))
    into.pressedButton = buttonFromWire(batch.pressedButton)
  elif batch.pressedButton != 0 and into.pressedButton == PointerButton.None:
    into.pressedButton = buttonFromWire(batch.pressedButton)
  if batch.hasReleased:
    into.pointerReleased = some(vec2(batch.releasedX, batch.releasedY))
    into.releasedButton = buttonFromWire(batch.releasedButton)
  elif batch.releasedButton != 0 and into.releasedButton == PointerButton.None:
    into.releasedButton = buttonFromWire(batch.releasedButton)
  into.held = batch.held
  into.middleHeld = batch.middleHeld
  into.pressure = batch.pressure
  into.tiltX = batch.tiltX
  into.tiltY = batch.tiltY
  into.pinchScale = batch.pinchScale
  into.timestamp = batch.timestamp
  into.wheel += vec2(batch.wheelX, batch.wheelY)
  for wire in batch.keys: into.keys.add keyFromWire(wire)
  for wire in batch.released: into.released.add keyFromWire(wire)

