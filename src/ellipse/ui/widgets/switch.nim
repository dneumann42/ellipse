import ./context

widget focusable Switch(ui: var WidgetUi, label: string, on: var bool) -> WidgetNode:
  emits Toggled
  if ui.activated(id):
    on = not on
    emit Toggled(id: id, on: on)
  ui.gui.build:
    box(id, id = id, width = px(ui.font.textWidth(label, 16) + 58), height = 34'px):
      fill(if on: ui.theme.accent else: ui.theme.field, 10, localArea(rect(8, 7, 36, 20)))
      PaintCircle(fill: if on: ui.theme.onAccent else: ui.theme.muted,
                  area: localArea(rect(if on: 26 else: 10, 9, 16, 16)))
      ui.textPaint(label, 16, ui.theme.text, insetArea(50, 0, 2, 0))
      if focused(id):
        outline(ui.theme.accent)
