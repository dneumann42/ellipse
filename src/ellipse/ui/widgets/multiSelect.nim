import ./[context, checkbox, popover]

type Selection* = set[0..63]

widget MultiSelect(key: string, labels: openArray[string],
                              selection: var Selection, placeholder = "None selected",
                              width = 250'f32) -> WidgetNode {.category = "input", Focusable, Region.}:
  ## stays open while toggling
  emits Picked
  let popKey = childId(key, "pop")
  if activated(id):
    setCurrentPopup(if currentPopup() == id: WidgetId() else: id)
  elif currentPopup() == id and pressedOutside(popKey, id):
    setCurrentPopup(WidgetId())
  if currentPopup() == id and takeKey(Escape):
    setCurrentPopup(WidgetId())
  let open = currentPopup() == id
  var label = ""
  for index in selection:
    if index < labels.len:
      if label.len > 0: label.add ", "
      label.add labels[index]
  if label.len == 0: label = placeholder
  let vst = visualState(id)
  let ink = if vst == WidgetState.Disabled: theme.muted
            elif vst == WidgetState.Depressed: shade(theme.text, 0.72'f32)
            else: theme.text
  let trigger = currentUi().gui.build:
    box(id, id = id, width = px(width), height = 36'px):
      fill(controlFill(id, false))
      outline(if open: theme.accent else: controlBorder(id))
      textPaint(label, 16, ink, insetArea(10, 0, 30, 0))
      PaintTriangle(corners: (if open: [vec2(0, 1), vec2(1, 1), vec2(0.5, 0)]
                              else: [vec2(0, 0), vec2(1, 0), vec2(0.5, 1)]),
                    triangleColor: theme.muted,
                    area: DrawArea(x: 1, y: 0.5, width: 0, height: 0, offsetX: -24,
                                   offsetY: -3, offsetWidth: 10, offsetHeight: 6))
  if open:
    ## dock flush to the trigger's actual bounds (see ComboBox)
    let actualW = block:
      let bounds = widgetBounds(id)
      if bounds.isSome: bounds.get.w else: width
    var items: seq[WidgetNode]
    var flips: seq[tuple[index: int, on: bool]]
    for index in 0 ..< min(64, labels.len):
      var checked = index in selection
      let choice = index
      handleEvents:
        event Toggled(e):
          flips.add (choice, e.on)
        items.add Checkbox(childId(key, $index), labels[index], checked)
    for flip in flips:
      if flip.on: selection.incl flip.index
      else: selection.excl flip.index
      emit Picked(id: id, index: flip.index)
    popover(popKey, id, column(items, gap = 3'px, align = AlignStart,
               width = px(actualW - 12)),
               offsetY = 4)
  trigger
