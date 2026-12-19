import chroma
import ./context

widget Toast(message: string) -> WidgetNode {.category = "overlay", Region.}:
  box(WidgetId(), width = px(textWidth(message, 16) + 30), height = 42'px):
    PaintRoundedShadow(shadowFill: color(0, 0, 0, 0.30'f32),
                       shadowRadius: 6, shadowBlur: 12,
                       shadowOffset: vec2(0, 4))
    fill(theme.accent)
    textPaint(message, 16, theme.onAccent)
