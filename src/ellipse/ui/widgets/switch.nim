import ./context

widget Switch(label: string, on: var bool) -> WidgetNode {.category = "input", Focusable, Region.}:
  emits Toggled
  if activated(id):
    on = not on
    emit Toggled(id: id, on: on)
  let vst = visualState(id)
  let trackBase = if on: theme.accent else: theme.field
  let trackTarget = if vst == WidgetState.Disabled: withAlpha(trackBase, 0.45'f32)
                    elif vst == WidgetState.Depressed: shade(trackBase, 0.72'f32)
                    else: trackBase
  let track = animColor(widgetId(id.widgetIdLabel & "/track"),
    trackTarget, parent = id)
  let knobX = animate(widgetId(id.widgetIdLabel & "/knob"),
    if on: 26'f32 else: 10'f32, spring(300, 34), parent = id)
  let knobBase = if on: theme.onAccent else: theme.muted
  let knobTarget = if vst == WidgetState.Disabled: withAlpha(knobBase, 0.45'f32)
                   elif vst == WidgetState.Depressed: shade(knobBase, 0.8'f32)
                   else: knobBase
  let knobInk = animColor(widgetId(id.widgetIdLabel & "/knobInk"),
    knobTarget, parent = id)
  let ink = if vst == WidgetState.Disabled: theme.muted else: theme.text
  let isFocused = isFocused(id)
  box(id, id = id, width = px(textWidth(label, 16) + 58), height = 34'px):
    fill(track, 10, localArea(rect(8, 7, 36, 20)))
    PaintCircle(fill: knobInk,
                area: localArea(rect(knobX, 9, 16, 16)))
    textPaint(label, 16, ink, insetArea(50, 0, 2, 0))
    if isFocused:
      outline(controlBorder(id))
