import ./[context, label]

widget Labeled(ui: var WidgetUi, label: string, control: WidgetNode) -> WidgetNode:
  column([Label(ui, label, size = 14, muted = true), control], gap = 2'px).withSizing(grow = 1)
