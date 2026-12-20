import std/strutils
import ellipse/ui/widgets

widget ModelTypeField(key: string, value: var string, choices: openArray[string],
                      width = 130'f32, pickerKey = "") -> WidgetNode {.Region.}:
  let field = TextField(widgetId(key), value, "type", width = width)
  let query = value.strip().toLowerAscii()
  var matches: seq[string]
  for name in choices:
    if query.len == 0 or query in name.toLowerAscii():
      matches.add name
  # Keep the picker available when replacing an existing type or typing a
  # compound type. A partial name narrows the picker to matching types.
  if value in choices or matches.len == 0:
    matches = @choices
  let comboKey = if pickerKey.len > 0: pickerKey else: key & "combo"
  var selected = matches.find(value)
  var picked = -1
  let combo = handleEvents:
    event Picked(e):
      picked = e.index
    ComboBox(widgetId(comboKey), comboKey, matches, selected,
      placeholder = "Pick type", width = 120)
  if picked in 0 ..< matches.len:
    value = matches[picked]
  row([field, combo], gap = 4'px)
