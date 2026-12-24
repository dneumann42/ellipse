## GlyphField: inspector editor for IconGlyph-typed props (the glyph
## of IconButton/Icon calls). The bound value is the source glyph
## ident ("IconSave"); the name field edits the kebab name ("save")
## and a valid name writes through at once. The toggle button shows
## the current glyph and opens a popover: search field on top, then
## a virtualized scrollable grid of glyph cells filtered by the
## search text. Picking a cell writes the ident and closes the grid.

import std/[strutils, tables]
import ellipse/ui/widgets
import ../model/properties

const
  GridCols = 8
  CellSize = 36'f32
  CellGap = 2'f32
  RowHeight = CellSize + CellGap
  PageRows = 9
  PageHeight = PageRows.float32 * RowHeight

widget GlyphField(value: var string, scroll: var ScrollPosition,
                  width = 170'f32) -> WidgetNode {.Focusable, Region.}:
  let key = id.widgetIdLabel
  let toggleId = childId(key, "toggle")
  let nameId = childId(key, "name")
  let searchId = childId(key, "search")
  let trackId = childId(key, "scrolltrack")
  let viewId = childId(key, "grid")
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
      scroll = ScrollPosition()
  elif currentPopup() == toggleId and pressedOutside(popKey, toggleId):
    setCurrentPopup(WidgetId())
  if currentPopup() == toggleId and takeKey(Escape):
    setCurrentPopup(WidgetId())
  let toggleBtn = IconButton(toggleId, iconByName(kebab),
    width = px(ControlHeight), height = px(ControlHeight))
  if currentPopup() == toggleId:
    var query = numberValues.getOrDefault(searchId, kebab)
    let queryBefore = query
    let searchField = TextField(searchId, query, "search glyphs",
      width = 315'f32)
    if query != queryBefore:
      numberValues[searchId] = query
      scroll = ScrollPosition()
    let q = query.strip().toLowerAscii()
    var names: seq[string]
    for entry in AllIcons:
      if q.len == 0 or q in entry.name:
        names.add entry.name
    let rowCount = (names.len + GridCols - 1) div GridCols
    let contentH = rowCount.float32 * RowHeight
    let shown = scrollWindowOffset(popKey, trackId, contentH, PageHeight, scroll)
    let window = visibleItems(shown, PageHeight, RowHeight, rowCount)
    let gridWidth = GridCols.float32 * CellSize + (GridCols - 1).float32 * CellGap
    var picked = ""
    let cells = scrollWindow(viewId, gridWidth, PageHeight,
        vec2(0, window.a.float32 * RowHeight - shown)):
      var rows: seq[WidgetNode]
      if rowCount == 0:
        rows.add Label("no matches", size = 13, height = 22)
      for r in window:
        var rowCells: seq[WidgetNode]
        for c in 0 ..< GridCols:
          let idx = r * GridCols + c
          if idx >= names.len: break
          let nm = names[idx]
          let cell = IconButton(childId(key, "g/" & nm), iconByName(nm),
            width = px(CellSize), height = px(CellSize)):
            event Pressed:
              picked = nm
          rowCells.add cell
        rows.add row(rowCells, gap = px(CellGap), height = px(CellSize), align = AlignStart)
      column(rows, gap = px(CellGap), align = AlignStart)
    if picked.len > 0:
      value = glyphIdentFor(picked)
      draft = picked
      numberValues[id] = picked
      setCurrentPopup(WidgetId())
    else:
      let track = scrollBarNode(trackId, contentH, PageHeight, scroll)
      let grid = currentUi().gui.build:
        Column(gap = 4'px, padding = 4'px):
          insert searchField
          insert row([cells, track], gap = px(ScrollbarGap), align = AlignStart)
      popover(popKey, toggleId, grid, offsetY = 4)
  Row(gap = 4'px):
    insert toggleBtn
    insert nameField
