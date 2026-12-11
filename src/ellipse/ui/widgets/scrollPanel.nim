import ./[context, scrollbar]

widget ScrollPanel(ui: var WidgetUi, key: string, items: openArray[string],
                   position: var ScrollPosition, visible = 5,
                   horizontal = false) -> WidgetNode:
  ## Virtualizes fixed-size text rows or horizontal cards.
  let id = widgetId(key)
  let trackId = childId(key, "scrollbar")
  let itemSize = if horizontal: 142'f32 else: 30'f32
  let page = max(visible, 1).float32 * itemSize
  let content = items.len.float32 * itemSize
  let previous = ui.gui.widgetBounds(id)
  let previousTrack = ui.gui.widgetBounds(trackId)
  let origin = previous.get(rect(0, 0, 0, 0))
  let body = if horizontal: rect(origin.x, origin.y, page, origin.h)
             else: rect(origin.x, origin.y, origin.w, page)
  let wheel = ui.takeWheel(body)
  position.offset -= (if horizontal and wheel.x != 0: wheel.x else: wheel.y) * itemSize
  ui.scrollbar(trackId, previousTrack.get(rect(0, 0, 0, 0)), content, page, position, horizontal)
  position.offset = clamp(position.offset, 0'f32, max(0'f32, content - page))
  let first = int(position.offset / itemSize)
  let current = position
  let theme = ui.theme
  let bar = CustomDraw(paint: proc(artist: Artist2D; bounds: Rect; options: DrawOptions) =
    artist.scrollbarPaint(bounds, content, page, current, theme, horizontal))
  let track = ui.gui.build:
    box(trackId, id = trackId, width = px(if horizontal: page else: 9'f32),
        height = px(if horizontal: 9'f32 else: page), shrink = 0):
      bar
  var nodes: seq[WidgetNode]
  for i in first ..< min(first + max(visible, 1), items.len):
    let label = items[i]
    let cellId = if i == first: id else: childId(key, $i)
    let cell = ui.gui.build:
      box(cellId, id = cellId, width = px(if horizontal: itemSize else: 280'f32),
          height = px(if horizontal: 86'f32 else: itemSize)):
        fill(theme.field, area = insetArea(2, 2, 2, 2))
        ui.textPaint(label, 15, theme.text)
    nodes.add cell
  if nodes.len == 0:
    let empty = ui.gui.build:
      box(id, id = id, width = px(if horizontal: page else: 280'f32),
          height = px(if horizontal: 86'f32 else: page))
    nodes.add empty
  let data = if horizontal: row(nodes) else: column(nodes)
  if horizontal: column([data, track], gap = 4'px, align = AlignStart)
  else: row([data, track], gap = 4'px, align = AlignStart)
