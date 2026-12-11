import std/[algorithm, strutils]
import ./[context, button, label, scrollbar]

type
  TableColumn* = object
    title*: string
    width*: float32
    sortable*: bool
  TableSort* = object
    column*: int
    active*, descending*: bool

widget DataTable(ui: var WidgetUi, key: string, columns: openArray[TableColumn],
                 rows: openArray[seq[string]], sort: var TableSort,
                 selected: var int, scroll: var ScrollPosition,
                 visibleRows = 5) -> WidgetNode:
  emits Picked
  let id = widgetId(key)
  let trackId = childId(key, "scrollbar")
  var header: seq[WidgetNode]
  var resorted = -1
  var width = 0'f32
  let heights = 34'f32
  for index, col in columns:
    width += col.width
    let active = sort.active and sort.column == index
    if col.sortable:
      let title = col.title & (if not active: "" elif sort.descending: " ▾" else: " ▴")
      let choice = index
      handleEvents:
        event Pressed:
          resorted = choice
        header.add Button(childId(key, "header" & $index), ui, title, width = col.width,
                          selected = active)
    else:
      let cell = ui.gui.build:
        box(WidgetId(), width = px(col.width), height = 36'px, shrink = 0):
          fill(ui.theme.panel)
          ui.textPaint(col.title, 16, ui.theme.muted)
      header.add cell
  if resorted >= 0:
    let active = sort.active and sort.column == resorted
    sort = TableSort(column: resorted, active: true, descending: active and not sort.descending)
    scroll.offset = 0
  var order = newSeq[int](rows.len)
  for i in 0 ..< rows.len: order[i] = i
  if sort.active and sort.column in 0 ..< columns.len:
    let data = @rows
    let state = sort
    order.sort(proc(a, b: int): int =
      let x = if state.column < data[a].len: data[a][state.column] else: ""
      let y = if state.column < data[b].len: data[b][state.column] else: ""
      var compared: int
      try:
        compared = cmp(parseFloat(x), parseFloat(y))
      except ValueError:
        compared = cmp(x, y)
      if compared == 0: cmp(a, b)
      elif state.descending: -compared else: compared)
  let page = max(1, visibleRows).float32 * heights
  let content = rows.len.float32 * heights
  let prior = ui.gui.widgetBounds(trackId).get(rect(0, 0, 0, 0))
  let wheel = ui.takeWheel(rect(prior.x - width - 4, prior.y, width + 13, prior.h))
  scroll.offset -= wheel.y * heights
  ui.scrollbar(trackId, prior, content, page, scroll)
  scroll.offset = clamp(scroll.offset, 0'f32, max(0'f32, content - page))
  let first = int(scroll.offset / heights)
  var body: seq[WidgetNode]
  for i in first ..< min(first + max(1, visibleRows), order.len):
    let index = order[i]
    let rowId = childId(key, "row" & $index)
    registerFocus(rowId)
    ui.noteFocusStop(rowId)
    let isFocused = ui.focused(rowId)
    if ui.activated(rowId):
      if selected != index:
        selected = index
        emit Picked(id: id, index: index)
    let shade = if selected == index: ui.theme.accent
                elif i mod 2 == 0: ui.theme.panel else: ui.theme.field
    let ink = if selected == index: ui.theme.onAccent else: ui.theme.text
    var paints: seq[DrawCommand]
    var x = 0'f32
    for col, cell in columns:
      if col < rows[index].len:
        paints.add ui.textPaint(rows[index][col], 14, ink,
          localArea(rect(x + 10, 0, max(0'f32, cell.width - 18), heights)))
      x += cell.width
    let node = ui.gui.build:
      box(rowId, id = rowId, width = px(width), height = px(heights)):
        fill(shade, 2)
        if isFocused:
          outline(ui.theme.accent)
        for paint in paints:
          paint
    body.add node
  if body.len == 0:
    body.add Label(ui, "No rows to display.", muted = true)
  let current = scroll
  let theme = ui.theme
  let bar = CustomDraw(paint: proc(artist: Artist2D; bounds: Rect; options: DrawOptions) =
    artist.scrollbarPaint(bounds, content, page, current, theme))
  let track = ui.gui.build:
    box(trackId, id = trackId, width = 9'px, height = px(page), shrink = 0):
      bar
  column([row(header), row([column(body), track], gap = 4'px)], gap = 4'px,
         align = AlignStart)
