import ./context

widget Label(ui: var WidgetUi, label: string, size = 16'f32,
             height = 28'f32, muted = false) -> WidgetNode:
  let ink = if muted: ui.theme.muted else: ui.theme.text
  ui.gui.build:
    box(WidgetId(), width = px(ui.font.textWidth(label, size) + 20), height = px(height)):
      ui.textPaint(label, size, ink)
