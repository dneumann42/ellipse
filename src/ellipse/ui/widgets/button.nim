import ./context

widget Button(ui: var WidgetUi, label: string, selected = false,
                        width = Length(), height = px(36),
                        enabled = true) -> WidgetNode {.Focusable, Interactive.}:
  let bg = ui.controlFill(id, selected)
  let ink = if interaction.disabled: ui.theme.muted
            elif selected: ui.theme.onAccent else: ui.theme.text
  let widthLength = if width.isSet: width
                    else: px(ui.font.textWidth(label, 16) + 24)
  ui.gui.build:
    box(id, id = id, width = widthLength, height = height, shrink = 0):
      fill(bg)
      outline(ui.controlBorder(id))
      ui.textPaint(label, 16, ink)
