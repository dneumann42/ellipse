## HTML-style table primitives: the caller composes head/body rows out of
## cells, and the Table container owns only the viewport work - column and
## row windowing, scrollbars, wheel routing. Sorting, filtering and
## selection stay with the caller (see sortedTableOrder/toggleTableSort).

import std/[algorithm, strutils, tables]
import ./[context, label, scrollbar]

type
  TableSort* = object
    column*: int
    active*, descending*: bool

  TableTextAlign* = enum
    taLeft, taCenter, taRight

  TableCellBody* = proc(ui: var WidgetUi; row, col: int;
                        shift, width: float32): WidgetNode {.closure.}
    ## builds one <td> for (row, col) inside the row's region, so the row
    ## background paints underneath it. `shift` is how many px of this
    ## column are scrolled off the left edge (first visible column only);
    ## `width` is the layout width to build at (clamped to the viewport)
  TableHeaderBody* = proc(ui: var WidgetUi; col: int;
                          shift, width: float32): WidgetNode {.closure.}
  TableRowBody* = proc(ui: var WidgetUi; col: int;
                       shift, width: float32): WidgetNode {.closure.}
  TableAdornerBody* = proc(ui: var WidgetUi): WidgetNode {.closure.}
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

widget TableCell(ui: var WidgetUi, width: float32, text: string,
                 height = 34'f32, align = taLeft, muted = false,
                 selected = false, shift = 0'f32) -> WidgetNode:
  ## one <td>: fixed-size box, text clipped to the column, no fill of its
  ## own (the row paints behind it)
  let ink = if selected: ui.theme.onAccent
            elif muted: ui.theme.muted else: ui.theme.text
  let textW = ui.font.textWidth(text, 14)
  let x = case align
    of taLeft: 10'f32
    of taCenter: max(10'f32, (width - textW) / 2)
    of taRight: max(10'f32, width - textW - 10)
  ui.gui.build:
    box(WidgetId(), width = px(width), height = px(height), shrink = 0):
      ui.textPaint(text, 14, ink,
                   localArea(rect(x - shift, 0,
                                  max(0'f32, width - (x - shift) - 10),
                                  height)))

widget TableHeaderCell(ui: var WidgetUi, title: string, width: var float32,
                       sortable = true, active = false, descending = false,
                       height = 36'f32, minWidth = 48'f32, resizable = false,
                       leading: TableAdornerBody,
                       trailing: TableAdornerBody,
                       shift = 0'f32) -> WidgetNode {.Focusable.}:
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
  let theme = ui.theme
  let boundsOpt = ui.gui.widgetBounds(id)
  let hasBounds = boundsOpt.isSome
  let bounds = boundsOpt.get(rect(0, 0, 0, 0))
  ## hit rect from the bg box origin + known size (the box itself is
  ## zero-height; bounds-based sampling would never contain the pointer)
  let hit = rect(bounds.x, bounds.y, width, height)
  template inside(point: untyped): bool =
    hasBounds and ui.visible.contains(point) and hit.contains(point) and
      not ui.gui.occluded(id, point)
  let handleW = 8'f32
  var resizing = false
  if resizable and hasBounds:
    let strip = rect(bounds.x + bounds.w - handleW, bounds.y, handleW, height)
    let press = ui.pressIn(id, strip)
    if press.isSome:
      ui.columnDrags[id] = vec2(press.get.x, width)
      ui.capture(id, ckEwResize)
      ui.pointerUsed = true
      resizing = true
    elif ui.capturing(id).isSome:
      let drag = ui.columnDrags.getOrDefault(id, vec2(0, width))
      width = clamp(drag.y + (ui.capturing(id).get.x - drag.x), minWidth, 4096'f32)
      resizing = true
    else:
      ui.columnDrags.del(id)
  let isDisabled = ui.visualState(id, sortable) == wsDisabled
  let isFocused = ui.focused(id)
  let pointer = ui.input.pointer
  let isHovered = inside(pointer)
  var pressedNow = false
  if sortable and not resizing and not isDisabled:
    let press = ui.pressIn(id, hit)
    if press.isSome and not ui.pointerUsed and inside(press.get):
      ui.pointerUsed = true
      pressedNow = true
    if keyActivated(id): pressedNow = true
  if pressedNow:
    emit Pressed()
  let targetBg = if isDisabled: theme.panel
    elif resizing or pressedNow: blendInk(theme.panel, theme.accent, 0.30'f32)
    elif active: blendInk(theme.panel, theme.accent, 0.20'f32)
    elif isHovered: blendInk(theme.panel, theme.border, 0.55'f32)
    else: theme.panel
  let bg = ui.animColor(widgetId(id.widgetIdLabel & "/hfill"), targetBg, parent = id)
  let ink = if sortable and not isDisabled: theme.text else: theme.muted
  if not ui.cursorSuppressed():
    if resizable and hasBounds:
      let p = ui.input.pointer
      if p.x >= bounds.x + bounds.w - handleW and bounds.contains(p):
        ui.noteCursor(id, ckEwResize)
      elif sortable:
        ui.noteCursor(id, ckPointer)
    elif sortable:
      ui.noteCursor(id, ckPointer)
  ## background paints first, so the title built below lands on top
  ui.gui.paintAt(0, id, fill(bg, 0,
    DrawArea(offsetX: -shift, offsetWidth: shift, offsetHeight: height)))
  ui.gui.paintAt(1, id, fill(theme.border, 0,
                             localArea(rect(-shift, height, width + shift, 1))))
  ui.gui.paintAt(2, id, fill(if resizing: theme.accent
                        else: withAlpha(theme.border, 0.45'f32), 0,
                        localArea(rect(width - 1, 0, 1, height + 1))))
  if isFocused:
    ui.gui.paintAt(3, id, outline(theme.accent,
      DrawArea(offsetX: 0.5 - shift, offsetY: 0.5, offsetWidth: -1 + shift,
               offsetHeight: height - 1)))
  var content: seq[WidgetNode]
  ## adornments and title may shrink to zero: in a narrowed (partially
  ## scrolled-off) cell they clip at the cell edge instead of painting
  ## over the next column
  if not leading.isNil:
    content.add leading(ui).withSizing(limits = SizeLimits(min: px(0)))
  ## clamp explicitly: a 0-width rowNode target reads as unset and the
  ## row would measure full content width, painting the title unclipped
  ## past the cell (and past the table border) in narrowed cells
  let titleNode = ui.gui.build:
    box(WidgetId(),
        width = px(min(ui.font.textWidth(title, 14) + 4,
                       max(0'f32, width - 20))),
        height = px(height)):
      ui.textPaint(title, 14, ink,
                   DrawArea(offsetX: -shift, offsetWidth: shift - 4))
  content.add titleNode.withSizing(limits = SizeLimits(min: px(0)))
  let spacer = ui.gui.build:
    box(WidgetId(), width = px(0), height = px(1))
  content.add spacer.withSizing(grow = 1)
  if not trailing.isNil:
    content.add trailing(ui).withSizing(limits = SizeLimits(min: px(0)))
  if active:
    let arrow = ui.gui.build:
      box(WidgetId(), width = px(14), height = px(height), shrink = 0):
        PaintTriangle(corners: (if descending:
            [vec2(0, 0), vec2(1, 0), vec2(0.5, 1)]
          else: [vec2(0, 1), vec2(1, 1), vec2(0.5, 0)]),
          triangleColor: ink,
          area: localArea(rect(2, (height - 6) / 2, 10, 6)))
    content.add arrow
  ## row width is content-box: subtract the padding or the cell measures
  ## 20px wide and every following column shifts right
  let rowNode = row(content, gap = 6'px,
                    padding = Insets(left: 10'px, right: 10'px),
                    width = px(max(0'f32, width - 20)), height = px(height),
                    align = AlignCenter)
  ## a 1px box carries the cell id (bounds origin); the paints extend
  ## over the content row behind it (the Section trick)
  let bgBox = ui.gui.build:
    box(id, id = id, width = px(width), height = px(1), shrink = 0)
  column([bgBox, rowNode], gap = 0'px, align = AlignStart)

widget TableRow(ui: var WidgetUi, cells: TableRowBody, cols: int,
                width: float32, height = 34'f32, selected = false,
                shade = Color(), shifts = newSeq[float32](),
                widths = newSeq[float32]()) -> WidgetNode {.Focusable.}:
  ## one <tr>: paints the row fill behind its cells (selected accent,
  ## depressed tint, hover lift, else the caller's zebra `shade` - zero =
  ## theme.field), then invokes `cells` per column inside this region so
  ## the fill replays underneath them. emits Pressed when activated;
  ## rows are tab stops. activation is sampled manually against a hit
  ## rect derived from the bg box origin + known size, like
  ## TableHeaderCell.
  emits Pressed
  let theme = ui.theme
  let boundsOpt = ui.gui.widgetBounds(id)
  let hasBounds = boundsOpt.isSome
  let bounds = boundsOpt.get(rect(0, 0, 0, 0))
  let hit = rect(bounds.x, bounds.y, width, height)
  template inside(point: untyped): bool =
    hasBounds and ui.visible.contains(point) and hit.contains(point) and
      not ui.gui.occluded(id, point)
  let press = ui.pressIn(id, hit)
  var pressedNow = false
  if press.isSome and not ui.pointerUsed and inside(press.get):
    ui.pointerUsed = true
    ui.capture(id, ckPointer)
    pressedNow = true
  if keyActivated(id): pressedNow = true
  if pressedNow:
    emit Pressed()
  let depressed = ui.capturing(id).isSome and inside(ui.input.pointer)
  let base = if shade.a == 0: theme.field else: shade
  let fillInk = if selected: theme.accent
    elif depressed: withAlpha(theme.accent, 0.4'f32)
    elif inside(ui.input.pointer): blendInk(base, theme.border, 0.5'f32)
    else: base
  let bgBox = ui.gui.build:
    box(id, id = id, width = px(width), height = px(1), shrink = 0)
  ui.gui.paintAt(0, id, fill(fillInk, 0, DrawArea(offsetHeight: height)))
  if ui.focused(id):
    ui.gui.paintAt(1, id, outline(theme.accent,
      DrawArea(offsetX: 0.5, offsetY: 0.5, offsetWidth: -1,
               offsetHeight: height - 1)))
  var cellNodes: seq[WidgetNode]
  for c in 0 ..< cols:
    let cShift = if c < shifts.len: shifts[c] else: 0'f32
    let cWidth = if c < widths.len: widths[c] else: width
    cellNodes.add cells(ui, c, cShift, cWidth)
  column([bgBox, row(cellNodes, gap = 0'px, width = px(width),
                     height = px(height), align = AlignStart)],
         gap = 0'px, align = AlignStart)

widget TableHead(ui: var WidgetUi, rows: openArray[WidgetNode]) -> WidgetNode:
  ## <thead>: a column of header rows
  column(rows, gap = 0'px, align = AlignStart)

widget TableBody(ui: var WidgetUi, rows: openArray[WidgetNode]) -> WidgetNode:
  ## <tbody>: a column of body rows
  column(rows, gap = 0'px, align = AlignStart)

widget Table(ui: var WidgetUi, key: string, widths: openArray[float32],
             rowCount: int,
             scrollX: var ScrollPosition, scrollY: var ScrollPosition,
             selected = -1, viewportWidth = 0'f32, visibleRows = 0,
             rowHeight = 34'f32, headerHeight = 36'f32,
             headerCell: TableHeaderBody,
             cell: TableCellBody) -> WidgetNode:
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
  let vTrackId = childId(key, "scrollbar")
  let hTrackId = childId(key, "scrollbar-x")
  let theme = ui.theme
  var cum = @[0'f32]
  for w in widths: cum.add cum[^1] + w
  let totalW = cum[^1]
  let hScroll = viewportWidth > 0 and totalW > viewportWidth
  let pageW = if hScroll: viewportWidth else: totalW
  let vScroll = visibleRows > 0 and rowCount > visibleRows
  let pageRows = if visibleRows > 0: max(1, visibleRows) else: rowCount
  let pageH = pageRows.float32 * (rowHeight + 1)
  let contentH = rowCount.float32 * (rowHeight + 1)
  ## rows pitch at rowHeight+1: each row root carries a 1px bg strip on top
  let pitch = rowHeight + 1
  let hasHead = not headerCell.isNil
  let headH = if hasHead: headerHeight + 1 else: 0'f32
  let rootH = headH + (if vScroll: pageH else: max(contentH, 28'f32)) +
              (if hScroll: 9'f32 else: 0)
  let enough = ui.gui.widgetBounds(id).get(rect(0, 0, 0, 0))
  if vScroll or hScroll:
    let wheel = ui.takeWheel(id, rect(enough.x, enough.y, enough.w, rootH))
    if vScroll:
      scrollY.offset -= wheel.y * (rowHeight + 1)
    if hScroll:
      ## SDL wheel.x is positive scrolling right; shift+wheel folds the
      ## vertical wheel (down = negative y) into horizontal too
      var dx = wheel.x
      if dx == 0 and (keyHeld(LShift) or keyHeld(RShift)):
        dx = -wheel.y
      scrollX.offset += dx * 48'f32
  let priorV = ui.gui.widgetBounds(vTrackId).get(rect(0, 0, 0, 0))
  let priorH = ui.gui.widgetBounds(hTrackId).get(rect(0, 0, 0, 0))
  if vScroll:
    ui.scrollbar(vTrackId, priorV, contentH, pageH, scrollY)
    scrollY.offset = clamp(scrollY.offset, 0'f32, max(0'f32, contentH - pageH))
  if hScroll:
    ui.scrollbar(hTrackId, priorH, totalW, pageW, scrollX, horizontal = true)
    scrollX.offset = clamp(scrollX.offset, 0'f32, totalW - pageW)
  ## column window: first column containing the offset, partial shift on
  ## its left, layout widths clamped to the viewport on the right
  var firstCol = 0
  if hScroll:
    while firstCol + 1 < widths.len and cum[firstCol + 1] <= scrollX.offset:
      inc firstCol
  let shiftX = if hScroll: scrollX.offset - cum[firstCol] else: 0'f32
  var lastCol = firstCol
  while lastCol < widths.len and cum[lastCol] - scrollX.offset < pageW:
    inc lastCol
  var layoutShift: seq[float32]
  var layoutWidth: seq[float32]
  var cursor = 0'f32
  for c in firstCol ..< lastCol:
    let cShift = if c == firstCol: shiftX else: 0'f32
    let cWidth = min(widths[c] - cShift, pageW - cursor)
    layoutShift.add cShift
    layoutWidth.add max(0'f32, cWidth)
    cursor += max(0'f32, cWidth)
  let sliceW = cursor
  let firstRow = if vScroll: int(scrollY.offset / pitch) else: 0
  let lastRow = min(firstRow + pageRows, rowCount)
  var pickedRow = -1
  var bodyRows: seq[WidgetNode]
  for i in firstRow ..< lastRow:
    let choice = i
    let shade = if (i - firstRow) mod 2 == 0: theme.panel else: theme.field
    let rowBody: TableRowBody =
      proc(u: var WidgetUi; col: int; shift, width: float32): WidgetNode {.closure.} =
        cell(u, choice, firstCol + col, shift, width)
    var rowNode: WidgetNode
    handleEvents:
      event Pressed:
        pickedRow = choice
      rowNode = TableRow(childId(key, "row" & $i), ui, rowBody,
                         cols = lastCol - firstCol, width = sliceW,
                         height = rowHeight, selected = selected == i,
                         shade = shade, shifts = layoutShift,
                         widths = layoutWidth)
    bodyRows.add rowNode
  if bodyRows.len == 0:
    bodyRows.add Label(ui, "No rows to display.", muted = true)
  if pickedRow >= 0:
    emit Picked(id: id, index: pickedRow)
  let bodyNode = TableBody(ui, bodyRows)
  let extraW = if vScroll: 13'f32 else: 0
  let rootW = pageW + extraW
  ## 1px box carrying the table id at its origin (bounds for wheel
  ## routing); the frame paints extend over the parts behind it
  let bgBox = ui.gui.build:
    box(id, id = id, width = px(rootW), height = px(1), shrink = 0)
  var parts: seq[WidgetNode] = @[bgBox]
  if hasHead:
    var headCells: seq[WidgetNode]
    for c in firstCol ..< lastCol:
      headCells.add headerCell(ui, c, layoutShift[c - firstCol],
                               layoutWidth[c - firstCol])
    parts.add TableHead(ui, [row(headCells, gap = 0'px, align = AlignStart)])
  if vScroll:
    let curY = scrollY
    let bar = CustomDraw(paint: proc(artist: Artist2D; bounds: Rect;
                                     options: DrawOptions) =
      artist.scrollbarPaint(bounds, contentH, pageH, curY, theme))
    let track = ui.gui.build:
      box(vTrackId, id = vTrackId, width = 9'px, height = px(pageH), shrink = 0):
        bar
    parts.add row([bodyNode, track], gap = 4'px, align = AlignStart)
  else:
    parts.add bodyNode
  if hScroll:
    let curX = scrollX
    let barX = CustomDraw(paint: proc(artist: Artist2D; bounds: Rect;
                                      options: DrawOptions) =
      artist.scrollbarPaint(bounds, totalW, pageW, curX, theme, horizontal = true))
    let trackX = ui.gui.build:
      box(hTrackId, id = hTrackId, width = px(pageW), height = px(9), shrink = 0):
        barX
    parts.add trackX
  ## fill goes under everything; the outline is appended last so it
  ## replays over the row fills at the edges instead of under them
  ui.gui.paintAt(0, id, fill(theme.field, 0, DrawArea(offsetHeight: rootH - 1)))
  ui.gui.paint(id, OutlineRoundedRect(roundedStroke: theme.border,
                                      cornerRadius: 0,
                                      area: DrawArea(offsetX: 0.5, offsetY: 0.5,
                                                     offsetWidth: -1,
                                                     offsetHeight: rootH - 2)))
  column(parts, gap = 0'px, width = px(rootW), height = px(rootH),
         overflowX = OvClip, overflowY = OvClip, align = AlignStart)
