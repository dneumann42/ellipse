import ./context

widget focusable Button(ui: var WidgetUi, label: string, selected = false,
                        width = Length(), height = px(36),
                        enabled = true) -> WidgetNode:
  ## `width` and `height` are layout lengths: plain numbers or `px` stay
  ## pixels, `pt` scales with the font, `vw`/`vh` and `fraction()` use the
  ## viewport, and `cw`/`ch` take a fraction of the parent container. A
  ## width of zero is derived from the label instead.
  emits Pressed
  if enabled and ui.activated(id):
    emit Pressed(id: id)
  let bg = ui.controlFill(id, selected)
  let ink = if not enabled: ui.theme.muted
            elif selected: ui.theme.onAccent else: ui.theme.text
  let widthLength = if width.isSet: width
                    else: px(ui.font.textWidth(label, 16) + 24)
  ui.gui.build:
    box(id, id = id, width = widthLength, height = height, shrink = 0):
      fill(bg)
      outline(ui.controlBorder(id))
      ui.textPaint(label, 16, ink)
