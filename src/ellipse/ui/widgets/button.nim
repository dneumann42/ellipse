import ./context

widget Button(label = "Button", selected = false,
                        width = Length(), height = px(36),
                        enabled = true) -> WidgetNode {.category = "controls", Focusable, Interactive, Region.}:
  let bg = controlFill(id, selected)
  let ink = if interaction.disabled: theme.muted
            elif selected: theme.onAccent else: theme.text
  let widthLength = if width.isSet: width
                    else: px(textWidth(label, 16) + 24)
  box(id, id = id, width = widthLength, height = height, shrink = 0):
    fill(bg)
    outline(controlBorder(id))
    textPaint(label, 16, ink)
