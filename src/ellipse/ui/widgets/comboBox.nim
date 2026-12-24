import ./[context, button, popover]

widget ComboBox(key: string, labels: openArray[string],
                          selected: var int, placeholder = "Pick one",
                          width = 250'f32, height = px(ControlHeight)) -> WidgetNode {.category = "input", Focusable, Region.}:
  emits Picked
  let popKey = childId(key, "pop")
  if activated(id):
    setCurrentPopup(if currentPopup() == id: WidgetId() else: id)
  elif currentPopup() == id and pressedOutside(popKey, id):
    setCurrentPopup(WidgetId())
  if currentPopup() == id and takeKey(Escape):
    setCurrentPopup(WidgetId())
  let open = currentPopup() == id
  let vst = visualState(id)
  let ink = if vst == WidgetState.Disabled: theme.muted
            elif vst == WidgetState.Depressed: shade(theme.text, 0.72'f32)
            else: theme.text
  let label = if selected in 0 ..< labels.len: labels[selected] else: placeholder
  let trigger = currentUi().gui.build:
    box(id, id = id, width = px(width), height = height):
      fill(controlFill(id, false))
      outline(if open: theme.accent else: controlBorder(id))
      textPaint(label, ControlTextSize, ink, insetArea(8, 0, 22, 0))
      PaintTriangle(corners: (if open: [vec2(0, 1), vec2(1, 1), vec2(0.5, 0)]
                              else: [vec2(0, 0), vec2(1, 0), vec2(0.5, 1)]),
                    triangleColor: theme.muted,
                    area: DrawArea(x: 1, y: 0.5, width: 0, height: 0, offsetX: -16,
                                   offsetY: -2, offsetWidth: 8, offsetHeight: 4))
  if open:
    ## dock flush to the trigger's actual bounds: layouts may stretch
    ## the trigger past the declared width (e.g. Labeled grow in a row)
    let actualW = block:
      let bounds = widgetBounds(id)
      if bounds.isSome: bounds.get.w else: width
    var options: seq[WidgetNode]
    var picked = -1
    for index, option in labels:
      let choice = index
      let optionButton = Button(childId(key, $index), option,
          width = actualW - 12, selected = selected == index):
        event Pressed:
          picked = choice
      options.add optionButton
    if picked >= 0:
      selected = picked
      setCurrentPopup(WidgetId())
      emit Picked(id: id, index: picked)
    else:
      popover(popKey, id, column(options, gap = 3'px), offsetY = 4)
  trigger
