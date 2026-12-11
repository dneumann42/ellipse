import ./context

widget CardRow(cards: openArray[WidgetNode]) -> WidgetNode:
  row(cards, gap = 12'px)
