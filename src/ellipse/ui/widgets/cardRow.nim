import ./context

widget CardRow(cards: openArray[WidgetNode]) -> WidgetNode {.category = "layout", Container.}:
  row(cards, gap = 12'px)
