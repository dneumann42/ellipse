import ./[context, button, popover]

widget ComboBox(ui: var WidgetUi, key: string, labels: openArray[string],
                          selected: var int, placeholder = "Pick one",
                          width = 250'f32, height = 36'px) -> WidgetNode {.Focusable.}:
  emits Picked
  let popKey = childId(key, "pop")
  if ui.activated(id):
    ui.popup = if ui.popup == id: WidgetId() else: id
  elif ui.popup == id and ui.pressedOutside(popKey, id):
    ui.popup = WidgetId()
  if ui.popup == id and ui.takeKey(Escape):
    ui.popup = WidgetId()
  let open = ui.popup == id
  let vst = ui.visualState(id)
  let ink = if vst == wsDisabled: ui.theme.muted
            elif vst == wsDepressed: shade(ui.theme.text, 0.72'f32)
            else: ui.theme.text
  let label = if selected in 0 ..< labels.len: labels[selected] else: placeholder
  let trigger = ui.gui.build:
    box(id, id = id, width = px(width), height = height):
      fill(ui.controlFill(id, false))
      outline(if open: ui.theme.accent else: ui.controlBorder(id))
      ui.textPaint(label, 16, ink, insetArea(10, 0, 30, 0))
      PaintTriangle(corners: (if open: [vec2(0, 1), vec2(1, 1), vec2(0.5, 0)]
                              else: [vec2(0, 0), vec2(1, 0), vec2(0.5, 1)]),
                    triangleColor: ui.theme.muted,
                    area: DrawArea(x: 1, y: 0.5, width: 0, height: 0, offsetX: -24,
                                   offsetY: -3, offsetWidth: 10, offsetHeight: 6))
  if open:
    ## dock flush to the trigger's actual bounds: layouts may stretch
    ## the trigger past the declared width (e.g. Labeled grow in a row)
    let actualW = block:
      let bounds = ui.gui.widgetBounds(id)
      if bounds.isSome: bounds.get.w else: width
    var options: seq[WidgetNode]
    var picked = -1
    for index, option in labels:
      let choice = index
      let optionButton = Button(childId(key, $index), ui, option,
          width = actualW - 12, selected = selected == index):
        event Pressed:
          picked = choice
      options.add optionButton
    if picked >= 0:
      selected = picked
      ui.popup = WidgetId()
      emit Picked(id: id, index: picked)
    else:
      ui.popover(popKey, id, column(options, gap = 3'px), offsetY = 4)
  trigger
