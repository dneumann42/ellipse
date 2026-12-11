import ./context

widget Toolbar(children: openArray[WidgetNode], align = AlignCenter) -> WidgetNode:
  row(children, gap = 8'px, align = align)
