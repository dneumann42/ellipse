import std/options
import vmath
import ./protocol
import ../ui/widgets/context

proc keyToWire*(key: KeyEvent): KeyMsg =
  KeyMsg(kind: uint8(ord(key.kind)), shift: key.shift, ctrl: key.ctrl, alt: key.alt,
    ch: int32(key.ch), text: key.text)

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
  result = KeyEvent(
    kind: (if wire.kind <= uint8(ord(KeyEventKind.Insert)): KeyEventKind(wire.kind) else: None),
    shift: wire.shift, ctrl: wire.ctrl, alt: wire.alt,
    ch: (if wire.ch >= 0 and wire.ch <= 255: char(wire.ch) else: '\0'),
    text: wire.text)

proc buttonFromWire(wire: uint8): PointerButton {.inline.} =
  if wire <= uint8(ord(pbOther)): PointerButton(wire) else: pbNone

proc mergeInput*(into: var WidgetInput; batch: InputMsg) =
  into.pointer = vec2(batch.pointerX, batch.pointerY)
  if batch.hasPressed:
    into.pressed = some(vec2(batch.pressedX, batch.pressedY))
    into.pressedButton = buttonFromWire(batch.pressedButton)
  elif batch.pressedButton != 0 and into.pressedButton == pbNone:
    into.pressedButton = buttonFromWire(batch.pressedButton)
  if batch.hasReleased:
    into.pointerReleased = some(vec2(batch.releasedX, batch.releasedY))
    into.releasedButton = buttonFromWire(batch.releasedButton)
  elif batch.releasedButton != 0 and into.releasedButton == pbNone:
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

