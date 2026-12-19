import ./[context, tabStrip]

widget TabbedView(key: string, tabs: openArray[string],
                  selected: var int, page: WidgetNode) -> WidgetNode {.category = "navigation", Region.}:
  let strip = TabStrip( key, tabs, selected)
  column([strip, page], gap = 10'px)
