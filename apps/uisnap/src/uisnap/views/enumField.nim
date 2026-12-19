## EnumField: inspector editor for enum-typed props (justify, align,
## overflow). A combo box of human labels; the bound value stays the
## exact source enum name ("SpaceBetween", "OvAuto"), which
## model/properties validates on every write. An unrecognised bound
## value shows as the placeholder and is left untouched until picked.

import std/strutils
import ellipse/ui/widgets

widget EnumField(value: var string, labels: openArray[string],
                 names: openArray[string],
                 width = 170'f32) -> WidgetNode {.Focusable, Region.}:
  var idx = names.find(value.strip())
  let before = idx
  let combo = ComboBox(id, id.widgetIdLabel, labels, idx,
    placeholder = value.strip(), width = width, height = px(controlHeight))
  if idx != before and idx in 0 ..< names.len:
    value = names[idx]
  combo
