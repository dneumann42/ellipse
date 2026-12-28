import ./[context, label]

widget Labeled(label: string, control: WidgetNode) -> WidgetNode {.category = "layout", Region.}:
  column([Label(label, size = 14, muted = true), control], gap = 2'px).withSizing(grow = 1)

widget LabeledId(id: WidgetId, label: string, control: WidgetNode) -> WidgetNode {.category = "layout", Region.}:
  column([Label(label, size = 14, muted = true), control], gap = 2'px).withSizing(grow = 1)
