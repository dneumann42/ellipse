import ./[context, regions]

template linearContainer(id: WidgetId; body: untyped): WidgetNode =
  # Anonymous layout wrappers compose directly into their parent's layout.
  # An explicit ID gives callers a region whose bounds they can query.
  if id == WidgetId():
    body
  else:
    region(id):
      body

widget Row(children: openArray[WidgetNode], id = WidgetId(), gap = px(0),
           padding = Insets(), justify = JustifyStart, align = AlignStretch,
           width = Length(), height = Length(), overflow = OverflowMode.Visible,
           overflowX = OverflowMode.Inherit, overflowY = OverflowMode.Inherit) -> WidgetNode {.category = "layout", Container.}:
  linearContainer(id, row(children, gap = gap, padding = padding,
    justify = justify, align = align, width = width, height = height,
    overflow = overflow, overflowX = overflowX, overflowY = overflowY))

widget Column(children: openArray[WidgetNode], id = WidgetId(), gap = px(0),
              padding = Insets(), justify = JustifyStart, align = AlignStretch,
              width = Length(), height = Length(), overflow = OverflowMode.Visible,
              overflowX = OverflowMode.Inherit, overflowY = OverflowMode.Inherit) -> WidgetNode {.category = "layout", Container.}:
  linearContainer(id, column(children, gap = gap, padding = padding,
    justify = justify, align = align, width = width, height = height,
    overflow = overflow, overflowX = overflowX, overflowY = overflowY))
