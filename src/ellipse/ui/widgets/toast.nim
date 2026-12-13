import chroma
import ./context

widget Toast(ui: var WidgetUi, message: string) -> WidgetNode:
  ui.gui.build:
    box(WidgetId(), width = px(ui.font.textWidth(message, 16) + 30), height = 42'px):
      PaintRoundedShadow(shadowFill: color(0, 0, 0, 0.30'f32),
                         shadowRadius: 6, shadowBlur: 12,
                         shadowOffset: vec2(0, 4))
      fill(ui.theme.accent)
      ui.textPaint(message, 16, ui.theme.onAccent)
