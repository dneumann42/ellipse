import ./context

widget focusable Checkbox(ui: var WidgetUi, label: string, checked: var bool) -> WidgetNode:
  emits Toggled
  if ui.activated(id):
    checked = not checked
    emit Toggled(id: id, on: checked)
  ui.gui.build:
    box(id, id = id, width = px(ui.font.textWidth(label, 16) + 38), height = 34'px):
      fill(if checked: ui.theme.accent else: ui.theme.field,
           area = localArea(rect(8, 8, 18, 18)))
      if checked:
        ui.textPaint("✓", 14, ui.theme.onAccent, localArea(rect(10, 7, 16, 20)))
      ui.textPaint(label, 16, ui.theme.text, insetArea(34, 0, 2, 0))
      if focused(id):
        outline(ui.theme.accent)
