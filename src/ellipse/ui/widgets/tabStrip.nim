import ./[context, button]

widget TabStrip(ui: var WidgetUi, key: string, labels: openArray[string],
                selected: var int) -> WidgetNode:
  emits Picked
  var tabs: seq[WidgetNode]
  var picked = -1
  for index, label in labels:
    let tabId = childId(key, $index)
    let choice = index
    handleEvents:
      event Pressed:
        picked = choice
      tabs.add Button(tabId, ui, label, selected = selected == index)
  if picked >= 0 and picked != selected:
    selected = picked
    emit Picked(id: widgetId(key), index: picked)
  row(tabs, gap = 6'px)
