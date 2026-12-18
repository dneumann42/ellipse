import ./context

widget Checkbox(ui: var WidgetUi, label: string, checked: var bool) -> WidgetNode {.Focusable.}:
  emits Toggled
  if ui.activated(id):
    checked = not checked
    emit Toggled(id: id, on: checked)
  let vst = ui.visualState(id)
  let trackBase = if checked: ui.theme.accent else: ui.theme.field
  let trackTarget = if vst == wsDisabled: withAlpha(trackBase, 0.45'f32)
                    elif vst == wsDepressed: shade(trackBase, 0.72'f32)
                    else: trackBase
  let track = ui.animColor(widgetId(id.widgetIdLabel & "/track"),
    trackTarget, parent = id)
  let checkA = ui.animFloat(widgetId(id.widgetIdLabel & "/check"),
    if checked: 1'f32 else: 0'f32, mode = amDamp, rate = 16, parent = id)
  let ink = if vst == wsDisabled: ui.theme.muted else: ui.theme.text
  let isFocused = ui.focused(id)
  ui.gui.build:
    box(id, id = id, width = px(ui.font.textWidth(label, 16) + 38), height = 34'px):
      fill(track, area = localArea(rect(8, 8, 18, 18)))
      if checkA > 0.01'f32:
        ui.textPaint("✓", 14, withAlpha(ui.theme.onAccent, checkA),
                     localArea(rect(10, 7, 16, 20)))
      ui.textPaint(label, 16, ink, insetArea(34, 0, 2, 0))
      if isFocused:
        outline(ui.controlBorder(id))
