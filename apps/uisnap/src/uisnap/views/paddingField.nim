## PaddingField: inspector editor for Insets-typed props. One
## LengthField per side (top/right/bottom/left, the tuple converter
## order), each with its own unit menu, so sides can mix px/pt/
## fractions. The bound value is the plain inspector encoding from
## model/properties: "top, right, bottom, left" length texts.

import ellipse/ui/widgets
import ./lengthField
import ../model/properties

proc sideRow(tag: string; field: WidgetNode): WidgetNode =
  currentUi().gui.build:
    Row(gap = 4'px):
      Label(tag, size = 12, height = ControlHeight, muted = true)
        .withSizing(limits = SizeLimits(min: px(64), max: px(64)))
      insert field

widget PaddingField(value: var string) -> WidgetNode {.Focusable, Region.}:
  let parsed = parsePaddingText(value)
  var sides = if parsed.ok: parsed.sides else: ["0", "0", "0", "0"]
  let entry = sides
  var top = sides[0]
  var right = sides[1]
  var bottom = sides[2]
  var left = sides[3]
  let key = id.widgetIdLabel
  let topF = LengthField(widgetId(key & "/top"), top, width = 132)
  let rightF = LengthField(widgetId(key & "/right"), right, width = 132)
  let bottomF = LengthField(widgetId(key & "/bottom"), bottom, width = 132)
  let leftF = LengthField(widgetId(key & "/left"), left, width = 132)
  let now = [top, right, bottom, left]
  if now != entry:
    value = formatPaddingText(now)
  Column(gap = 4'px):
    sideRow("Top", topF)
    sideRow("Right", rightF)
    sideRow("Bottom", bottomF)
    sideRow("Left", leftF)
