import ./context

widget Toolbar(children: openArray[WidgetNode], align = AlignCenter) -> WidgetNode {.Container.}:
  row(children, gap = 8'px, align = align)
