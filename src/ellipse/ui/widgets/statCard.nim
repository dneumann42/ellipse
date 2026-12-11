import ./[context, label]

widget StatCard(ui: var WidgetUi, label: string, value: string, hint = "") -> WidgetNode:
  column([Label(ui, label, muted = true), Label(ui, value, size = 30, height = 42),
          Label(ui, hint, size = 13, muted = true)],
         padding = Insets(left: 10'px)).withSizing(grow = 1)
