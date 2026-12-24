import ./[context, scrollbar]

widget ScrollPanel(key: string, items: openArray[string],
                   position: var ScrollPosition, visible = 5,
                   horizontal = false) -> WidgetNode {.category = "scrolling", Region.}:
  let viewId = childId(key, "viewport")
  let trackId = childId(key, "scrollbar")
  let itemSize = if horizontal: 142'f32 else: 30'f32
  let page = max(visible, 1).float32 * itemSize
  let content = items.len.float32 * itemSize
  let shown = scrollWindowOffset(viewId, trackId, content, page, position, horizontal)
  let window = visibleItems(shown, page, itemSize, items.len)
  let shift = window.a.float32 * itemSize - shown
  let width = if horizontal: page else: 280'f32
  let height = if horizontal: 86'f32 else: page
  let translation = if horizontal: vec2(shift, 0) else: vec2(0, shift)
  let data = scrollWindow(viewId, width, height, translation):
    var nodes: seq[WidgetNode]
    for i in window:
      let label = items[i]
      let cellId = if i == window.a: widgetId(key) else: childId(key, $i)
      let cell = currentUi().gui.build:
        box(cellId, id = cellId, width = px(if horizontal: itemSize else: 280'f32),
            height = px(if horizontal: 86'f32 else: itemSize), shrink = 0):
          fill(theme.field, area = insetArea(2, 2, 2, 2))
          textPaint(label, 15, theme.text)
      nodes.add cell
    if horizontal: row(nodes, gap = 0'px) else: column(nodes, gap = 0'px)
  let track = scrollBarNode(trackId, content, page, position, horizontal)
  if horizontal: column([data, track], gap = px(ScrollbarGap), align = AlignStart)
  else: row([data, track], gap = px(ScrollbarGap), align = AlignStart)
