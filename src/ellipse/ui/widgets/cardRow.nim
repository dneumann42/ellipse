import ./context

widget CardRow(cards: openArray[WidgetNode]) -> WidgetNode {.Container.}:
  row(cards, gap = 12'px)
