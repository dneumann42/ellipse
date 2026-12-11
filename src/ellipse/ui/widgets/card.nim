import ./[context, label]

widget Card(ui: var WidgetUi, title: string, body: WidgetNode,
            actions = default(WidgetNode)) -> WidgetNode:
  column([row([Label(ui, title, size = 19), actions], justify = SpaceBetween), body],
         gap = 6'px, padding = Insets(left: 10'px, right: 10'px, bottom: 8'px))
