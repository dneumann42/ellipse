import ./context

widget Badge(ui: var WidgetUi, label: string) -> WidgetNode:
  ui.gui.build:
    box(WidgetId(), width = px(ui.font.textWidth(label, 13) + 20), height = 26'px):
      fill(ui.theme.field)
      ui.textPaint(label, 13, ui.theme.accent)
