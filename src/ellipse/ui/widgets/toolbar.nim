import ./context

widget Toolbar(children: openArray[WidgetNode], align = AlignCenter) -> WidgetNode {.category = "navigation", Container.}:
  row(children, gap = 8'px, align = align)
