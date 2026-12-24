## HTML-style table primitives: the caller composes head/body rows out of
## cells, and the Table container owns only the viewport work - column and
## row windowing, scrollbars, wheel routing. Sorting, filtering and
## selection stay with the caller (see sortedTableOrder/toggleTableSort).

import std/[algorithm, strutils, tables]
import ./[context, label, regions, scrollbar]

type
  TableSort* = object
    column*: int
    active*, descending*: bool

  TableTextAlign* = enum
    Left, Center, Right

  TableCellBody* = proc(row, col: int;
                        shift, width: float32): WidgetNode {.closure.}
    ## builds one <td> for (row, col) inside the row's region, so the row
    ## background paints underneath it. Cells are passed their full
    ## column width. The viewport applies the shift during placement.
  TableHeaderBody* = proc(col: int;
                          shift, width: float32): WidgetNode {.closure.}
  TableRowBody* = proc(col: int;
                       shift, width: float32): WidgetNode {.closure.}
  TableAdornerBody* = proc(): WidgetNode {.closure.}
    ## builds a header adornment (icon, combobox, ...) inside the cell

func blendInk(a, b: chroma.Color; t: float32): chroma.Color =
  color(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t,
        a.b + (b.b - a.b) * t, a.a + (b.a - a.a) * t)

proc sortedTableOrder*(rows: openArray[seq[string]]; sort: TableSort): seq[int] =
  ## display order for `rows` under `sort`: a cell pair compares as numbers
  ## when both parse as floats, else as text; ties keep original order
  result = newSeq[int](rows.len)
  for i in 0 ..< rows.len: result[i] = i
  if sort.active and sort.column >= 0:
    let data = @rows
    let state = sort
    result.sort(proc(a, b: int): int =
      let x = if state.column < data[a].len: data[a][state.column] else: ""
      let y = if state.column < data[b].len: data[b][state.column] else: ""
      var compared: int
      try:
        compared = cmp(parseFloat(x), parseFloat(y))
      except ValueError:
        compared = cmp(x, y)
      if compared == 0: cmp(a, b)
      elif state.descending: -compared else: compared)

proc toggleTableSort*(sort: var TableSort; column: int) =
  ## header click: same column flips direction, a new one starts ascending
  let was = sort.active and sort.column == column
  sort = TableSort(column: column, active: true,
                   descending: was and not sort.descending)

widget TableCell(width: float32, text: string,
                 height = 34'f32, align = TableTextAlign.Left, muted = false,
                 selected = false, shift = 0'f32) -> WidgetNode {.category = "data", Region.}:
  ## one <td>: fixed-size box, text clipped to the column, no fill of its
  ## own (the row paints behind it)
  let ink = if selected: theme.onAccent
            elif muted: theme.muted else: theme.text
  let textW = textWidth(text, 14)
  let x = case align
    of Left: 10'f32
    of Center: max(10'f32, (width - textW) / 2)
    of Right: max(10'f32, width - textW - 10)
  box(WidgetId(), width = px(width), height = px(height), shrink = 0):
    textPaint(text, 14, ink,
                 localArea(rect(x - shift, 0,
                                max(0'f32, width - (x - shift) - 10),
                                height)))

widget TableHeaderCell(title: string, width: var float32,
                       sortable = true, active = false, descending = false,
                       height = 36'f32, minWidth = 48'f32, resizable = false,
                       leading: TableAdornerBody,
                       trailing: TableAdornerBody,
                       shift = 0'f32) -> WidgetNode {.category = "data", Focusable, Region.}:
  ## one <th>, integrated into the table instead of painted as a button:
  ## panel tint, bottom rule, column divider, sort arrow when active.
  ## `leading`/`trailing` build adornments (icons, a combobox, ...) inside
  ## the cell (adornments lay out in the shifted cell, so they lag the
  ## background paints by up to `shift` px in a partially-scrolled first
  ## column). emits Pressed on activation (click, or Enter/Space
  ## when focused) unless the press lands on the resize strip, which drags
  ## `width` instead. activation is sampled manually (like Slider), not
  ## via Interactive, so the strip can win the press.
  emits Pressed
  let theme = theme
  let hitId = rt.currentRegion()
  let boundsOpt = widgetBounds(id)
  let hasBounds = boundsOpt.isSome
  let bounds = boundsOpt.get(rect(0, 0, 0, 0))
  ## hit rect from the bg box origin + known size (the box itself is
  ## zero-height; bounds-based sampling would never contain the pointer)
  let hit = rect(bounds.x, bounds.y, width, height)
  template inside(point: untyped): bool =
    hasBounds and visible.contains(point) and hit.contains(point) and
      not occluded(id, point)
  const HandleW = 8
  var resizing = false
  if resizable and hasBounds:
    let strip = rect(bounds.x + bounds.w - HandleW, bounds.y, HandleW, height)
    let press = pressIn(hitId, strip)
    if press.isSome and not pointerUsed and inside(press.get):
      columnDrags[id] = vec2(press.get.x, width)
      capture(id, CursorKind.EwResize)
      pointerUsed = true
      resizing = true
    elif capturing(id).isSome:
      let drag = columnDrags.getOrDefault(id, vec2(0, width))
      width = clamp(drag.y + (capturing(id).get.x - drag.x), minWidth, 4096'f32)
      resizing = true
    else:
      columnDrags.del(id)
  let isDisabled = not sortable or cursorSuppressed()
  var pressedNow = false
  if sortable and not resizing and not isDisabled:
    let press = pressIn(hitId, hit)
    if press.isSome and not pointerUsed and inside(press.get):
      pointerUsed = true
      pressedNow = true
    if keyActivated(id): pressedNow = true
  if pressedNow:
    emit Pressed()
  let ink = if sortable and not isDisabled: theme.text else: theme.muted
  if not cursorSuppressed():
    if sortable: noteCursor(hitId, CursorKind.Pointer)
    if resizable: rt.note(ResizeCursorEdge, hitId, HandleW)
  discard region(childId(id.widgetIdLabel, "header-paint"), onChange(),
                 (height, width, shift, active, isDisabled, resizing, pressedNow)):
    let targetBg = if isDisabled: theme.panel
      elif resizing or pressedNow: blendInk(theme.panel, theme.accent, 0.30'f32)
      elif active: blendInk(theme.panel, theme.accent, 0.20'f32)
      elif hovered(hitId): blendInk(theme.panel, theme.border, 0.55'f32)
      else: theme.panel
    let bg = animColor(widgetId(id.widgetIdLabel & "/hfill"), targetBg, parent = id)
    paint(id, fill(bg, 0,
      DrawArea(offsetX: -shift, offsetWidth: shift, offsetHeight: height)))
    paint(id, fill(theme.border, 0, localArea(rect(-shift, height, width + shift, 1))))
    paint(id, fill(if resizing: theme.accent else: withAlpha(theme.border, 0.45'f32),
      0, localArea(rect(width - 1, 0, 1, height + 1))))
    if isFocused(id):
      paint(id, outline(theme.accent,
        DrawArea(offsetX: 0.5 - shift, offsetY: 0.5, offsetWidth: -1 + shift,
                 offsetHeight: height - 1)))
    box(id, id = id)
  let rowNode = region(childId(id.widgetIdLabel, "header-content")):
    var content: seq[WidgetNode]
    ## adornments and title may shrink to zero: in a narrowed (partially
    ## scrolled-off) cell they clip at the cell edge instead of painting
    ## over the next column
    if not leading.isNil:
      content.add leading().withSizing(limits = SizeLimits(min: px(0)))
    ## clamp explicitly: a 0-width rowNode target reads as unset and the
    ## row would measure full content width, painting the title unclipped
    ## past the cell (and past the table border) in narrowed cells
    let titleNode = currentUi().gui.build:
      box(WidgetId(),
          width = px(min(textWidth(title, 14) + 4,
                         max(0'f32, width - 20))),
          height = px(height)):
        textPaint(title, 14, ink,
                     DrawArea(offsetX: -shift, offsetWidth: shift - 4))
    content.add titleNode.withSizing(limits = SizeLimits(min: px(0)))
    let spacer = currentUi().gui.build:
      box(WidgetId(), width = px(0), height = px(1))
    content.add spacer.withSizing(grow = 1)
    if not trailing.isNil:
      content.add trailing().withSizing(limits = SizeLimits(min: px(0)))
    if active:
      let arrow = currentUi().gui.build:
        box(WidgetId(), width = px(14), height = px(height), shrink = 0):
          PaintTriangle(corners: (if descending:
              [vec2(0, 0), vec2(1, 0), vec2(0.5, 1)]
            else: [vec2(0, 1), vec2(1, 1), vec2(0.5, 0)]),
            triangleColor: ink,
            area: localArea(rect(2, (height - 6) / 2, 10, 6)))
      content.add arrow
    ## row width is content-box: subtract the padding or the cell measures
    ## 20px wide and every following column shifts right
    row(content, gap = 6'px,
                      padding = Insets(left: 10'px, right: 10'px),
                      width = px(max(0'f32, width - 20)), height = px(height),
                      align = AlignCenter)
  ## a 1px box carries the cell id (bounds origin); the paints extend
  ## over the content row behind it (the Section trick)
  let bgBox = currentUi().gui.build:
    box(id, id = id, width = px(width), height = px(1), shrink = 0)
  column([bgBox, rowNode], gap = 0'px, align = AlignStart)

widget TableRow(cells: TableRowBody, cols: int,
                width: float32, height = 34'f32, selected = false,
                shade = Color(), shifts = newSeq[float32](),
                widths = newSeq[float32]()) -> WidgetNode {.category = "data", Focusable, Region.}:
  ## one <tr>: paints the row fill behind its cells (selected accent,
  ## depressed tint, hover lift, else the caller's zebra `shade` - zero =
  ## theme.field), then invokes `cells` per column inside this region so
  ## the fill replays underneath them. emits Pressed when activated;
  ## rows are tab stops. activation is sampled manually against a hit
  ## rect derived from the bg box origin + known size, like
  ## TableHeaderCell.
  emits Pressed
  let theme = theme
  let hitId = rt.currentRegion()
  let boundsOpt = widgetBounds(id)
  let hasBounds = boundsOpt.isSome
  let bounds = boundsOpt.get(rect(0, 0, 0, 0))
  let hit = rect(bounds.x, bounds.y, width, height)
  template inside(point: untyped): bool =
    hasBounds and visible.contains(point) and hit.contains(point) and
      not occluded(id, point)
  let press = pressIn(hitId, hit)
  var pressedNow = false
  if press.isSome and not pointerUsed and inside(press.get):
    pointerUsed = true
    capture(id, CursorKind.Pointer)
    pressedNow = true
  if keyActivated(id): pressedNow = true
  if pressedNow:
    emit Pressed()
  let captured = capturing(id).isSome
  discard region(childId(id.widgetIdLabel, "row-paint"), onChange(),
                 (height, selected, shade, captured)):
    let over = hovered(hitId)
    let base = if shade.a == 0: theme.field else: shade
    let fillInk = if selected: theme.accent
      elif captured and over: withAlpha(theme.accent, 0.4'f32)
      elif over: blendInk(base, theme.border, 0.5'f32)
      else: base
    paint(id, fill(fillInk, 0, DrawArea(offsetHeight: height)))
    if isFocused(id):
      paint(id, outline(theme.accent,
        DrawArea(offsetX: 0.5, offsetY: 0.5, offsetWidth: -1,
                 offsetHeight: height - 1)))
    box(id, id = id)
  let bgBox = currentUi().gui.build:
    box(id, id = id, width = px(width), height = px(1), shrink = 0)
  let body = region(childId(id.widgetIdLabel, "row-content")):
    var cellNodes: seq[WidgetNode]
    for c in 0 ..< cols:
      let cShift = if c < shifts.len: shifts[c] else: 0'f32
      let cWidth = if c < widths.len: widths[c] else: width
      cellNodes.add cells(c, cShift, cWidth)
    row(cellNodes, gap = 0'px, width = px(width), height = px(height),
        align = AlignStart)
  column([bgBox, body], gap = 0'px, align = AlignStart)

widget TableHead(rows: openArray[WidgetNode]) -> WidgetNode {.category = "data".}:
  ## <thead>: a column of header rows
  column(rows, gap = 0'px, align = AlignStart)

widget TableBody(rows: openArray[WidgetNode]) -> WidgetNode {.category = "data".}:
  ## <tbody>: a column of body rows
  column(rows, gap = 0'px, align = AlignStart)

widget Table(key: string, widths: openArray[float32],
             rowCount: int,
             scrollX: var ScrollPosition, scrollY: var ScrollPosition,
             selected = -1, viewportWidth = 0'f32, visibleRows = 0,
             RowHeight = 34'f32, headerHeight = 36'f32,
             headerCell: TableHeaderBody,
             cell: TableCellBody) -> WidgetNode {.category = "data", Region.}:
  ## the <table> container: windows the caller's rows into a viewport.
  ## `cell`/`headerCell` build the visible cells inside the container's
  ## own region tree (so backgrounds paint underneath); pass a nil
  ## headerCell for a headerless table. viewportWidth > 0 with wider
  ## columns enables pixel-smooth horizontal scrolling (partial columns
  ## at both edges, clipped to the viewport); visibleRows > 0 enables
  ## vertical scrolling when the rows overflow it. emits Picked(index)
  ## with the grid row index on row activation - `selected` is the
  ## caller's to update.
  emits Picked
  let id = widgetId(key)
  let hit = rt.currentRegion()
  let vTrackId = childId(key, "scrollbar")
  let hTrackId = childId(key, "scrollbar-x")
  let theme = theme
  var cum = @[0'f32]
  for w in widths: cum.add cum[^1] + w
  let totalW = cum[^1]
  let hScroll = viewportWidth > 0 and totalW > viewportWidth
  let pageW = if hScroll: viewportWidth else: totalW
  let vScroll = visibleRows > 0 and rowCount > visibleRows
  let PageRows = if visibleRows > 0: max(1, visibleRows) else: rowCount
  let pageH = PageRows.float32 * (RowHeight + 1)
  let contentH = rowCount.float32 * (RowHeight + 1)
  ## rows pitch at RowHeight+1: each row root carries a 1px bg strip on top
  let pitch = RowHeight + 1
  let hasHead = not headerCell.isNil
  let headH = if hasHead: headerHeight + 1 else: 0'f32
  let bodyHeight = if vScroll: pageH else: max(contentH, 28'f32)
  let rootH = 1 + headH + bodyHeight + (if hScroll: ScrollbarWidth else: 0)
  let shownY = scrollWindowOffset(hit, vTrackId, contentH,
    (if vScroll: pageH else: contentH), scrollY)
  let shownX = scrollWindowOffset(hit, hTrackId, totalW, pageW, scrollX, horizontal = true)
  let clampedX = clamp(shownX, 0'f32, totalW - pageW)
  ## Select the columns intersecting the viewport, then move full-size cells.
  var firstCol = 0
  if hScroll:
    while firstCol + 1 < widths.len and cum[firstCol + 1] <= clampedX:
      inc firstCol
  var lastCol = firstCol
  while lastCol < widths.len and cum[lastCol] - clampedX < pageW:
    inc lastCol
  let shiftX = cum[firstCol] - shownX
  var layoutWidths: seq[float32]
  for c in firstCol ..< lastCol:
    layoutWidths.add widths[c]
  let shifts = newSeq[float32](layoutWidths.len)
  let sliceW = cum[lastCol] - cum[firstCol]
  let window = visibleItems(shownY, (if vScroll: pageH else: contentH), pitch, rowCount)
  var pickedRow = -1
  let bodyNode = scrollWindow(childId(key, "body-viewport"), pageW, bodyHeight,
      vec2(shiftX, window.a.float32 * pitch - shownY)):
    var bodyRows: seq[WidgetNode]
    for i in window:
      let choice = i
      let shade = if i mod 2 == 0: theme.panel else: theme.field
      let rowBody: TableRowBody =
        proc(col: int; shift, width: float32): WidgetNode {.closure.} =
          cell(choice, firstCol + col, shift, width)
      var rowNode: WidgetNode
      handleEvents:
        event Pressed:
          pickedRow = choice
        rowNode = TableRow(childId(key, "row" & $i), rowBody,
                           cols = lastCol - firstCol, width = sliceW,
                           height = RowHeight, selected = selected == i,
                           shade = shade, shifts = shifts,
                           widths = layoutWidths)
      bodyRows.add rowNode
    if rowCount == 0:
      bodyRows.add Label("No rows to display.", muted = true)
    TableBody(bodyRows)
  if pickedRow >= 0:
    emit Picked(id: id, index: pickedRow)
  let extraW = if vScroll: ScrollbarWidth + ScrollbarGap else: 0'f32
  let rootW = pageW + extraW
  let top = currentUi().gui.build:
    box(id, id = id, width = px(rootW), height = 1'px, shrink = 0)
  var parts = @[top]
  if hasHead:
    let headNode = scrollWindow(childId(key, "head-viewport"), pageW, headH, vec2(shiftX, 0)):
      var headCells: seq[WidgetNode]
      for c in firstCol ..< lastCol:
        headCells.add headerCell(c, 0, layoutWidths[c - firstCol])
      TableHead([row(headCells, gap = 0'px, align = AlignStart)])
    parts.add headNode
  if vScroll:
    let track = scrollBarNode(vTrackId, contentH, pageH, scrollY)
    parts.add row([bodyNode, track], gap = px(ScrollbarGap), align = AlignStart)
  else:
    parts.add bodyNode
  if hScroll:
    parts.add scrollBarNode(hTrackId, totalW, pageW, scrollX, horizontal = true)
  ## fill goes under everything; the outline is appended last so it
  ## replays over the row fills at the edges instead of under them
  paintAt(0, id, fill(theme.field, 0, DrawArea(offsetHeight: rootH - 1)))
  paint(id, OutlineRoundedRect(roundedStroke: theme.border,
                                      cornerRadius: 0,
                                      area: DrawArea(offsetX: 0.5, offsetY: 0.5,
                                                     offsetWidth: -1,
                                                     offsetHeight: rootH - 2)))
  column(parts, gap = 0'px, width = px(rootW), height = px(rootH),
         overflowX = OverflowMode.Clip, overflowY = OverflowMode.Clip, align = AlignStart)
