import std/[math, strutils, tables]
import ./[context, editing, button]

func shown(value: float; decimals: int): string =
  if decimals <= 0: $int(round(value)) else: formatFloat(value, ffDecimal, decimals)

widget NumberField(ui: var WidgetUi, key: string, value: var float,
                             step = 1.0, minimum = -1.0e9, maximum = 1.0e9,
                             decimals = 2, width = 112'f32,
                             stepper = true) -> WidgetNode {.Focusable.}:
  ## A numeric field with -/+ steppers, arrow keys and the wheel.
  ## Shift multiplies the step by 10 (keys and wheel alike); Enter
  ## commits and leaves the field. `width` is the text box width and
  ## `stepper` hides the buttons for compact rows (ColorPicker).
  emits NumberChanged
  let original = value
  var display = value.shown(decimals)
  if focused(id):
    var stored = ui.numberValues.getOrDefault(id, display)
    if gainedFocus(id): stored = display
    let edit = ui.editField(id, stored, false)
    if edit.changed:
      try:
        let parsed = parseFloat(stored)
        if classify(parsed) notin {fcNan, fcInf, fcNegInf}:
          value = clamp(parsed, minimum, maximum)
      except ValueError: discard
    for stroke in ui.input.keys:
      let unit = step * (if stroke.shift: 10.0 else: 1.0)
      case stroke.kind
      of Up: value = clamp(value + unit, minimum, maximum)
      of Down: value = clamp(value - unit, minimum, maximum)
      else: discard
    if value != original and not edit.changed: stored = value.shown(decimals)
    ui.numberValues[id] = stored
    display = stored
    if edit.committed:
      blur()
  # The wheel spins a hovered field (and takes the wheel from any
  # scroll container under it, as native spin boxes do).
  let wheel = ui.takeWheelOver(id)
  if wheel.y != 0:
    let unit = step * (if keyHeld(LShift) or keyHeld(RShift): 10.0 else: 1.0)
    value = clamp(value + (if wheel.y > 0: unit else: -unit), minimum, maximum)
    if focused(id):
      ui.numberValues[id] = value.shown(decimals)
      display = value.shown(decimals)
  var decrement, increment: WidgetNode
  var nudge = 0.0
  if stepper:
    decrement = Button(childId(key, "-"), ui, "-", width = 34):
      event Pressed:
        nudge -= step
    increment = Button(childId(key, "+"), ui, "+", width = 34):
      event Pressed:
        nudge += step
  if nudge != 0: value = clamp(value + nudge, minimum, maximum)
  if value != original: emit NumberChanged(id: id, value: value)
  if not focused(id): display = value.shown(decimals)
  var cells: seq[WidgetNode]
  if stepper: cells.add decrement
  cells.add ui.fieldNode(id, display, "", width, 1, 1)
  if stepper: cells.add increment
  row(cells, gap = 4'px)
