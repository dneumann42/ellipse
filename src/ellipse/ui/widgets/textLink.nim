import ./context

widget focusable TextLink(ui: var WidgetUi, label: string) -> WidgetNode:
  emits Pressed
  if ui.activated(id):
    emit Pressed(id: id)
  ui.gui.build:
    box(id, id = id, width = px(ui.font.textWidth(label, 16) + 20), height = 34'px):
      ui.textPaint(label, 16, ui.theme.accent)
      if focused(id):
        outline(ui.theme.accent)
