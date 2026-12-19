import ./[context, label]

widget Card(title: string, body: WidgetNode,
            actions = default(WidgetNode)) -> WidgetNode {.category = "layout", Region.}:
  column([row([Label( title, size = 19), actions], justify = SpaceBetween), body],
         gap = 6'px, padding = Insets(left: 10'px, right: 10'px, bottom: 8'px))
