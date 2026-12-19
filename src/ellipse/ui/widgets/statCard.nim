import ./[context, label]

widget StatCard(label: string, value: string, hint = "") -> WidgetNode {.category = "display", Region.}:
  column([Label( label, muted = true), Label( value, size = 30, height = 42),
          Label( hint, size = 13, muted = true)],
         padding = Insets(left: 10'px)).withSizing(grow = 1)
