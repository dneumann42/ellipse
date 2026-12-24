import ./context

widget Checkbox(label: string, checked: var bool) -> WidgetNode {.category = "input", Focusable, Region.}:
  emits Toggled
  if activated(id):
    checked = not checked
    emit Toggled(id: id, on: checked)
  let vst = visualState(id)
  let trackBase = if checked: theme.accent else: theme.field
  let trackTarget = if vst == WidgetState.Disabled: withAlpha(trackBase, 0.45'f32)
                    elif vst == WidgetState.Depressed: shade(trackBase, 0.72'f32)
                    else: trackBase
  let track = animColor(widgetId(id.widgetIdLabel & "/track"),
    trackTarget, parent = id)
  let checkA = animate(widgetId(id.widgetIdLabel & "/check"),
    if checked: 1'f32 else: 0'f32, damp(16), parent = id)
  let ink = if vst == WidgetState.Disabled: theme.muted else: theme.text
  let isFocused = isFocused(id)
  box(id, id = id, width = px(textWidth(label, 16) + 38), height = 34'px):
    fill(track, area = localArea(rect(8, 8, 18, 18)))
    if checkA > 0.01'f32:
      textPaint("✓", 14, withAlpha(theme.onAccent, checkA),
                   localArea(rect(10, 7, 16, 20)))
    textPaint(label, 16, ink, insetArea(34, 0, 2, 0))
    if isFocused:
      outline(controlBorder(id))
