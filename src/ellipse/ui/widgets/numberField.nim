import std/[math, strutils, tables]
import ./[context, editing, button]

func shown(value: float; decimals: int): string =
  if decimals <= 0: $int(round(value)) else: formatFloat(value, ffDecimal, decimals)

widget focusable NumberField(ui: var WidgetUi, key: string, value: var float,
                             step = 1.0, minimum = -1.0e9, maximum = 1.0e9,
                             decimals = 2) -> WidgetNode:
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
    if ui.input.hasKey(Up): value = clamp(value + step, minimum, maximum)
    if ui.input.hasKey(Down): value = clamp(value - step, minimum, maximum)
    if value != original and not edit.changed: stored = value.shown(decimals)
    ui.numberValues[id] = stored
    display = stored
  var decrement, increment: WidgetNode
  var nudge = 0.0
  handleEvents:
    event Pressed:
      nudge -= step
    decrement = Button(childId(key, "-"), ui, "−", width = 34)
  handleEvents:
    event Pressed:
      nudge += step
    increment = Button(childId(key, "+"), ui, "+", width = 34)
  if nudge != 0: value = clamp(value + nudge, minimum, maximum)
  if value != original: emit NumberChanged(id: id, value: value)
  if not focused(id): display = value.shown(decimals)
  row([decrement, ui.fieldNode(id, display, "", 112, 1, 1), increment], gap = 4'px)
