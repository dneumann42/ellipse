import ./[context, tabStrip]

widget TabbedView(ui: var WidgetUi, key: string, tabs: openArray[string],
                  selected: var int, page: WidgetNode) -> WidgetNode:
  let strip = TabStrip(ui, key, tabs, selected)
  column([strip, page], gap = 10'px)
