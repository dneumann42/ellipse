import ./context

widget Switch(ui: var WidgetUi, label: string, on: var bool) -> WidgetNode {.Focusable.}:
  emits Toggled
  if ui.activated(id):
    on = not on
    emit Toggled(id: id, on: on)
  let track = ui.animColor(widgetId(id.widgetIdLabel & "/track"),
    if on: ui.theme.accent else: ui.theme.field, parent = id)
  let knobX = ui.animFloat(widgetId(id.widgetIdLabel & "/knob"),
    if on: 26'f32 else: 10'f32, stiffness = 300, damping = 34, parent = id)
  let knobInk = ui.animColor(widgetId(id.widgetIdLabel & "/knobInk"),
    if on: ui.theme.onAccent else: ui.theme.muted, parent = id)
  ui.gui.build:
    box(id, id = id, width = px(ui.font.textWidth(label, 16) + 58), height = 34'px):
      fill(track, 10, localArea(rect(8, 7, 36, 20)))
      PaintCircle(fill: knobInk,
                  area: localArea(rect(knobX, 9, 16, 16)))
      ui.textPaint(label, 16, ui.theme.text, insetArea(50, 0, 2, 0))
      if focused(id):
        outline(ui.controlBorder(id))
