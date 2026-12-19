import ./context

widget Badge(label: string) -> WidgetNode {.category = "display", Region.}:
  box(WidgetId(), width = px(textWidth(label, 13) + 20), height = 26'px):
    fill(theme.field)
    textPaint(label, 13, theme.accent)
