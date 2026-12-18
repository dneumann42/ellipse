import ./context

widget Switch(ui: var WidgetUi, label: string, on: var bool) -> WidgetNode {.Focusable.}:
  emits Toggled
  if ui.activated(id):
    on = not on
    emit Toggled(id: id, on: on)
  let vst = ui.visualState(id)
  let trackBase = if on: ui.theme.accent else: ui.theme.field
  let trackTarget = if vst == wsDisabled: withAlpha(trackBase, 0.45'f32)
                    elif vst == wsDepressed: shade(trackBase, 0.72'f32)
                    else: trackBase
  let track = ui.animColor(widgetId(id.widgetIdLabel & "/track"),
    trackTarget, parent = id)
  let knobX = ui.animFloat(widgetId(id.widgetIdLabel & "/knob"),
    if on: 26'f32 else: 10'f32, stiffness = 300, damping = 34, parent = id)
  let knobBase = if on: ui.theme.onAccent else: ui.theme.muted
  let knobTarget = if vst == wsDisabled: withAlpha(knobBase, 0.45'f32)
                   elif vst == wsDepressed: shade(knobBase, 0.8'f32)
                   else: knobBase
  let knobInk = ui.animColor(widgetId(id.widgetIdLabel & "/knobInk"),
    knobTarget, parent = id)
  let ink = if vst == wsDisabled: ui.theme.muted else: ui.theme.text
  let isFocused = ui.focused(id)
  ui.gui.build:
    box(id, id = id, width = px(ui.font.textWidth(label, 16) + 58), height = 34'px):
      fill(track, 10, localArea(rect(8, 7, 36, 20)))
      PaintCircle(fill: knobInk,
                  area: localArea(rect(knobX, 9, 16, 16)))
      ui.textPaint(label, 16, ink, insetArea(50, 0, 2, 0))
      if isFocused:
        outline(ui.controlBorder(id))
