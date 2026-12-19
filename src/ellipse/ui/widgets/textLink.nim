import ./context

widget TextLink(label: string) -> WidgetNode {.category = "display", Focusable, Interactive, Region.}:
  let ink = if interaction.disabled: theme.muted
            elif interaction.depressed: shade(theme.accent, 0.72'f32)
            else: theme.accent
  let isFocused = interaction.focused
  box(id, id = id, width = px(textWidth(label, 16) + 20), height = 34'px):
    textPaint(label, 16, ink)
    if isFocused:
      outline(if interaction.disabled: theme.muted else: theme.accent)
