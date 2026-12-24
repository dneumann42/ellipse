import ./context

widget Button(label = "Button", selected = false,
                        width = Length(), height = px(ControlHeight),
                        enabled = true, flat = false) -> WidgetNode {.category = "controls", Focusable, Interactive, Region.}:
  let bg = controlFill(id, selected, flat)
  let ink = if interaction.disabled: theme.muted
            elif selected and flat: theme.accent
            elif selected: theme.onAccent else: theme.text
  let widthLength = if width.isSet: width
                    else: px(textWidth(label, ControlTextSize) + 16)
  box(id, id = id, width = widthLength, height = height, shrink = 0):
    fill(bg)
    if not flat or interaction.focused:
      outline(controlBorder(id))
    textPaint(label, ControlTextSize, ink, insetArea(8, 0, 8, 0))
