import ./[context, label]

widget Dialog(title: string, body: openArray[WidgetNode],
              footer: openArray[WidgetNode]) -> WidgetNode {.category = "overlay", Container, Region.}:
  column([Label( title, size = 26, height = 42), column(body, gap = 7'px),
          row(footer, gap = 8'px, justify = JustifyEnd)],
         gap = 12'px, padding = Insets(left: 14'px, top: 8'px, right: 14'px, bottom: 14'px))
