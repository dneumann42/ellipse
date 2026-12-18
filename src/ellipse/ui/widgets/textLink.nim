import ./context

widget TextLink(ui: var WidgetUi, label: string) -> WidgetNode {.Focusable, Interactive.}:
  let ink = if interaction.disabled: ui.theme.muted
            elif interaction.depressed: shade(ui.theme.accent, 0.72'f32)
            else: ui.theme.accent
  let isFocused = interaction.focused
  ui.gui.build:
    box(id, id = id, width = px(ui.font.textWidth(label, 16) + 20), height = 34'px):
      ui.textPaint(label, 16, ink)
      if isFocused:
        outline(if interaction.disabled: ui.theme.muted else: ui.theme.accent)
