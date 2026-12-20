## GlyphField: inspector editor for IconGlyph-typed props (the glyph
## of IconButton/Icon calls). The bound value is the source glyph
## ident ("iconSave"); the name field edits the kebab name ("save")
## and a valid name writes through at once. The toggle button shows
## the current glyph and opens a popover: search field on top, then
## a virtualized scrollable grid of glyph cells filtered by the
## search text. Picking a cell writes the ident and closes the grid.

import std/[strutils, tables]
import ellipse/ui/widgets
import ../model/properties

const
  gridCols = 8
  cellSize = 36'f32
  cellGap = 2'f32
  rowHeight = cellSize + cellGap
  pageRows = 9
  pageHeight = pageRows.float32 * rowHeight

widget GlyphField(value: var string, scroll: var ScrollPosition,
                  width = 170'f32) -> WidgetNode {.Focusable, Region.}:
  let key = id.widgetIdLabel
  let toggleId = childId(key, "toggle")
  let nameId = childId(key, "name")
  let searchId = childId(key, "search")
  let trackId = childId(key, "scrolltrack")
  let popKey = childId(key, "pop")
  var kebab = glyphKebabFor(value.strip())
  if kebab.len == 0 and hasIcon(value.strip()):
    kebab = value.strip()
  var draft = numberValues.getOrDefault(id, kebab)
  if draft != kebab and not focused(nameId):
    draft = kebab
  let draftBefore = draft
  let nameField = TextField(nameId, draft, "glyph name",
    width = max(40'f32, width - 36'f32))
  if draft != draftBefore:
    numberValues[id] = draft
    if hasIcon(draft.strip()):
      value = glyphIdentFor(draft.strip())
      kebab = draft.strip()
  if activated(toggleId):
    let opening = currentPopup() != toggleId
    setCurrentPopup(if opening: toggleId else: WidgetId())
    if opening:
      numberValues[searchId] = kebab
      scroll.offset = 0
  elif currentPopup() == toggleId and pressedOutside(popKey, toggleId):
    setCurrentPopup(WidgetId())
  if currentPopup() == toggleId and takeKey(Escape):
    setCurrentPopup(WidgetId())
  let toggleBtn = IconButton(toggleId, iconByName(kebab),
    width = px(controlHeight), height = px(controlHeight))
  if currentPopup() == toggleId:
    var query = numberValues.getOrDefault(searchId, kebab)
    let queryBefore = query
    let searchField = TextField(searchId, query, "search glyphs",
      width = 315'f32)
    if query != queryBefore:
      numberValues[searchId] = query
      scroll.offset = 0
    let q = query.strip().toLowerAscii()
    var names: seq[string]
    for entry in allIcons:
      if q.len == 0 or q in entry.name:
        names.add entry.name
    let rowCount = (names.len + gridCols - 1) div gridCols
    let contentH = rowCount.float32 * rowHeight
    let panel = currentUi().gui.layerPanel(popKey).get(rect(0, 0, 0, 0))
    let wheel = takeWheel(popKey, panel)
    scroll.offset -= wheel.y * rowHeight
    let prevTrack = widgetBounds(trackId).get(rect(0, 0, 0, 0))
    scrollbar(trackId, prevTrack, contentH, pageHeight, scroll)
    scroll.offset = clamp(scroll.offset, 0'f32, max(0'f32, contentH - pageHeight))
    let firstRow = int(scroll.offset / rowHeight)
    var picked = ""
    var rows: seq[seq[WidgetNode]]
    for r in firstRow ..< min(firstRow + pageRows, rowCount):
      var rowCells: seq[WidgetNode]
      for c in 0 ..< gridCols:
        let idx = r * gridCols + c
        if idx >= names.len: break
        let nm = names[idx]
        let cell = IconButton(childId(key, "g/" & nm), iconByName(nm),
          width = px(cellSize), height = px(cellSize)):
          event Pressed:
            picked = nm
        rowCells.add cell
      rows.add rowCells
    if picked.len > 0:
      value = glyphIdentFor(picked)
      draft = picked
      numberValues[id] = picked
      setCurrentPopup(WidgetId())
    else:
      let shownScroll = scroll
      let trackPaint = CustomDraw(paint: proc(artist: Artist2D; bounds: Rect;
          options: DrawOptions) =
        artist.scrollbarPaint(bounds, contentH, pageHeight, shownScroll, theme, false))
      let grid = currentUi().gui.build:
        Column(gap = 4'px, padding = 4'px):
          insert searchField
          Row(gap = 4'px):
            Column(gap = 2'px):
              if rows.len == 0:
                Label("no matches", size = 13, height = 22)
              for cells in rows:
                Row(gap = 2'px):
                  for cell in cells:
                    insert cell
            box(trackId, id = trackId, width = px(9), height = px(pageHeight),
                shrink = 0):
              trackPaint
      popover(popKey, toggleId, grid, offsetY = 4)
  Row(gap = 4'px):
    insert toggleBtn
    insert nameField
