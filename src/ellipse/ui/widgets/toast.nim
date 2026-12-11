import ./context

widget Toast(ui: var WidgetUi, message: string) -> WidgetNode:
  ui.gui.build:
    box(WidgetId(), width = px(ui.font.textWidth(message, 16) + 30), height = 42'px):
      fill(ui.theme.accent)
      ui.textPaint(message, 16, ui.theme.onAccent)
