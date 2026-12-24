## LengthField: inspector editor for Length-typed props. An amount
## field plus a unit menu button (px/pt/auto, with a submenu of common
## fractions under each fraction unit: vw/vh/cw/ch). The bound value
## is the plain inspector text ("120", "12 pt", "1/2 vw", "auto") that
## model/properties parses back into a source node.
##
## The amount draft follows NumberField: typed text lives in
## numberValues[id] while focused, and only a complete, valid amount
## is written to the bound value. A keystroke that can never lead to a
## valid amount (letters, '-', a second '.', ...) is reverted at once,
## so incorrect input never reaches the bound cell or the document.

import std/[strutils, tables]
import ellipse/ui/widgets
import ../model/properties

proc fractionItems(suffix: string): seq[MenuItem] =
  for f in CommonFractions:
    result.add menuItem($f.num & "/" & $f.den & " " & suffix,
      fractionHint(f.num, f.den))

proc lengthMenuItems(): seq[MenuItem] =
  result.add menuItem("px")
  result.add menuItem("pt")
  result.add menuItem("auto")
  result.add menuSeparator()
  result.add subMenu("vw \u2014 viewport width", fractionItems("vw"))
  result.add subMenu("vh \u2014 viewport height", fractionItems("vh"))
  result.add subMenu("cw \u2014 container width", fractionItems("cw"))
  result.add subMenu("ch \u2014 container height", fractionItems("ch"))

proc applyLengthPick*(picked, currentAmount: string): string =
  ## menu label -> new bound text; "" when the label is not a unit pick.
  ## Fraction picks carry their own amount; plain unit picks keep the
  ## current amount (0 when there is none, e.g. coming from auto)
  let amount = if currentAmount.strip().len > 0:
                 currentAmount.strip()
               else: "0"
  case picked
  of "px": formatLengthText(amount, 0)
  of "pt": formatLengthText(amount, 1)
  of "auto": "auto"
  else:
    let parsed = parseLengthText(picked)
    if parsed.ok and parsed.isFrac:
      formatLengthText(parsed.amountText, parsed.unit)
    else: ""

widget LengthField(value: var string, width = 170'f32) -> WidgetNode {.Focusable, Region.}:
  let parsed = parseLengthText(value)
  let unit = if parsed.ok: parsed.unit else: 0
  let boundAmount = if parsed.ok: parsed.amountText
                    elif value.strip().len > 0: value.strip()
                    else: ""
  var draft = numberValues.getOrDefault(id, boundAmount)
  if not focused(id) or gainedFocus(id):
    draft = boundAmount
  let draftBefore = draft
  var amountNode: WidgetNode
  if unit == LengthUnitAuto:
    amountNode = Label("automatic", size = 13, height = ControlHeight,
      muted = true)
  else:
    amountNode = TextField(id, draft, "0",
      width = max(56'f32, width - 64'f32))
  if focused(id) and unit != LengthUnitAuto and draft != draftBefore:
    if isLengthAmountPrefix(draft):
      let amount = parseLengthAmount(draft)
      if amount.ok:
        value = formatLengthText(draft.strip(), unit)
    else:
      draft = boundAmount
  numberValues[id] = draft
  var picked = ""
  var unitButton: WidgetNode
  handleEvents:
    event MenuPicked(e):
      picked = e.label
    unitButton = MenuTree(id.widgetIdLabel & "/unit",
      LengthUnitLabels[unit], lengthMenuItems(),
      height = px(ControlHeight))
  if picked.len > 0:
    let now = parseLengthText(value)
    let currentAmount = if now.ok and now.unit != LengthUnitAuto:
                          now.amountText
                        elif parseLengthAmount(draft).ok: draft
                        else: ""
    let pickedText = applyLengthPick(picked, currentAmount)
    if pickedText.len > 0:
      value = pickedText
      let applied = parseLengthText(value)
      draft = if applied.ok: applied.amountText else: ""
      numberValues[id] = draft
  Row(gap = 4'px):
    insert amountNode
    insert unitButton
