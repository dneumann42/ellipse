import ./context

widget Label(label = "Label", size = 16'f32,
             height = 28'f32, muted = false,
             id = WidgetId()) -> WidgetNode {.category = "display", Region.}:
  ## id (when set) also keys the box, so editor selection maps can
  ## address this label directly; empty keeps the automatic id
  let ink = if muted: theme.muted else: theme.text
  box(id, width = px(textWidth(label, size) + 20), height = px(height), id = id):
    textPaint(label, size, ink)
