import ./[context, button]

widget TabStrip(key: string, labels: openArray[string],
                selected: var int) -> WidgetNode {.category = "navigation", Region.}:
  emits Picked
  var tabs: seq[WidgetNode]
  var picked = -1
  for index, label in labels:
    let tabId = childId(key, $index)
    let choice = index
    let tab = Button(tabId, label, selected = selected == index, flat = true):
      event Pressed:
        picked = choice
    tabs.add tab.withSizing(shrink = 1, limits = SizeLimits(min: px(0)))
  if picked >= 0 and picked != selected:
    selected = picked
    emit Picked(id: widgetId(key), index: picked)
  row(tabs, gap = 3'px)
