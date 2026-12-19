import ./context

widget Label(label = "Label", size = 16'f32,
             height = 28'f32, muted = false) -> WidgetNode {.category = "display", Region.}:
  let ink = if muted: theme.muted else: theme.text
  box(WidgetId(), width = px(textWidth(label, size) + 20), height = px(height)):
    textPaint(label, size, ink)
