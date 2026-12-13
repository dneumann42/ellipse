## Drop-down menus, ported from the old ellipse: the items float in a
## popover under the trigger instead of pushing the layout down.
##
## Menus are Tab stops. On a focused trigger Enter, Space or Down opens it;
## in an open menu Up/Down move the highlight, Enter picks, Escape closes,
## and Left/Right step to the neighbouring menu of the bar (staying open).
## A click off the menu, or focus leaving the trigger, closes it. While one
## menu of the bar is open, hovering another trigger opens that one.
## Submenus open while the pointer rests on their row or travels into them.

import std/[macros, strutils]
import ./[context, popover]

type
  MenuItem* = object
    label*, shortcut*: string
    separator*: bool
    enabled*: bool
    children*: seq[MenuItem]

func menuItem*(label: string; shortcut = ""; enabled = true): MenuItem =
  ## A row that emits `MenuPicked(label)`; `shortcut` is a right-aligned hint.
  MenuItem(label: label, shortcut: shortcut, enabled: enabled)

macro subMenu*(args: varargs[untyped]): untyped =
  ## A submenu row. Two forms: `subMenu(label, children)` with an
  ## explicit `openArray[MenuItem]`, or `subMenu(label):` with a
  ## trailing block holding one menu-item expression per line.
  var items: seq[NimNode] = @[]
  for arg in args:
    items.add arg
  var blockArg: NimNode = nil
  if items.len > 0 and items[^1].kind == nnkStmtList:
    blockArg = items[^1]
    items.setLen(items.len - 1)
  if items.len == 0:
    error("subMenu: expected `subMenu(label, children)` or " &
      "`subMenu(label):` block", args)
  var childrenSrc: NimNode
  if blockArg != nil:
    if items.len > 1:
      error("subMenu: children passed both as argument and block",
        blockArg)
    childrenSrc = newNimNode(nnkBracket, blockArg)
    for stmt in blockArg:
      if stmt.kind == nnkCommentStmt:
        continue
      if stmt.kind in {nnkLetSection, nnkVarSection, nnkConstSection,
          nnkForStmt, nnkWhileStmt, nnkIfStmt, nnkWhenStmt,
          nnkDiscardStmt}:
        error("subMenu: block holds one menu item expression per line",
          stmt)
      childrenSrc.add stmt
  elif items.len == 2:
    childrenSrc = items[1]
  else:
    error("subMenu: expected `subMenu(label, children)` or " &
      "`subMenu(label):` block", args)
  result = newTree(nnkObjConstr, newIdentNode("MenuItem"),
    newTree(nnkExprColonExpr, newIdentNode("label"), items[0]),
    newTree(nnkExprColonExpr, newIdentNode("enabled"), newLit(true)),
    newTree(nnkExprColonExpr, newIdentNode("children"),
      newTree(nnkPrefix, newIdentNode("@"), childrenSrc)))
  result.copyLineInfo(args)

func menuSeparator*(): MenuItem =
  MenuItem(separator: true)

func menuItems*(labels: openArray[string]): seq[MenuItem] =
  ## The string form: "-" is a separator, "Label\tCtrl+S" carries a hint.
  for entry in labels:
    if entry == "-":
      result.add menuSeparator()
    else:
      let parts = entry.split('\t', maxsplit = 1)
      result.add menuItem(parts[0], if parts.len > 1: parts[1] else: "")

const
  rowHeight = 30'f32
  separatorHeight = 9'f32
  textSize = 15'f32

func selectable(item: MenuItem): bool = not item.separator and item.enabled

proc rowsWidth(ui: WidgetUi; items: openArray[MenuItem]): float32 =
  result = 200
  for item in items:
    var w = ui.font.textWidth(item.label, textSize) + 44
    if item.shortcut.len > 0: w += ui.font.textWidth(item.shortcut, 13) + 28
    result = max(result, w)

func subLayer(row: WidgetId): WidgetId = widgetId(row.widgetIdLabel & "/pop")

proc menuRows(ui: var WidgetUi; key: string; items: openArray[MenuItem];
              cursor, depth: int; picked: var string): WidgetNode =
  ## The rows of one popover; a pick lands in `picked`. The child popover
  ## overlaps its row by two pixels so the pointer's path from the row
  ## into the child stays inside one of the two panels.
  let width = ui.rowsWidth(items)
  var rows: seq[WidgetNode]
  var selectableIndex = -1
  for i, item in items:
    if item.separator:
      let theme = ui.theme
      let node = ui.gui.build:
        box(WidgetId(), width = px(width), height = px(separatorHeight)):
          PaintLine(lineFrom: vec2(0, 0.5), lineTo: vec2(1, 0.5),
                    lineColor: theme.border)
      rows.add node
      continue
    if item.enabled: inc selectableIndex
    let rowId = childId(key, $i)
    let hovered = ui.hovered(rowId)
    if item.children.len > 0:
      if hovered:
        ui.subMenu = rowId
      elif ui.subMenu == rowId and not ui.inLayer(rowId.subLayer, ui.input.pointer):
        ui.subMenu = WidgetId()
    let open = item.children.len > 0 and ui.subMenu == rowId
    let highlighted = item.enabled and
      (hovered or open or (depth == 0 and selectableIndex == cursor and item.enabled))
    if item.enabled and item.children.len == 0 and ui.clicked(rowId):
      picked = item.label
    let theme = ui.theme
    let ink = if not item.enabled: theme.muted
              elif highlighted: theme.onAccent else: theme.text
    let hint = if highlighted: theme.onAccent else: theme.muted
    let marker = if item.children.len > 0: "›" else: item.shortcut
    let markerSize = if item.children.len > 0: 17'f32 else: 13'f32
    let markerWidth = ui.font.textWidth(marker, markerSize)
    let hl = ui.animColor(widgetId(rowId.widgetIdLabel & "/hl"),
      if highlighted: theme.accent
      else: color(theme.accent.r, theme.accent.g, theme.accent.b, 0),
      parent = rowId)
    let node = ui.gui.build:
      box(rowId, id = rowId, width = px(width), height = px(rowHeight)):
        if hl.a > 0.004'f32:
          fill(hl, 5)
        ui.textPaint(item.label, textSize, ink, insetArea(12, 0, 12, 0))
        if marker.len > 0:
          ui.textPaint(marker, markerSize, hint,
            DrawArea(x: 1, width: 0, offsetX: -markerWidth - 14,
                     offsetWidth: markerWidth + 4))
    rows.add node
    if open:
      let child = ui.menuRows(rowId.widgetIdLabel, item.children, -1, depth + 1, picked)
      ui.popover(rowId.subLayer, rowId, child, point = AttachTopLeft,
                 anchorPoint = AttachTopRight, offsetX = -2, offsetY = -6,
                 z = PopoverZ + depth + 1)
  column(rows, gap = 2'px, align = AlignStart)

func selectableCount(items: openArray[MenuItem]): int =
  for item in items:
    if item.selectable: inc result

func selectableAt(items: openArray[MenuItem]; index: int): int =
  var n = -1
  for i, item in items:
    if item.selectable:
      inc n
      if n == index: return i
  -1

proc stepBar(ui: var WidgetUi; id: WidgetId; direction: int; open: bool) =
  let bar = ui.menuBarLast
  let at = bar.find(id)
  if at < 0 or bar.len < 2: return
  let next = bar[(at + direction + bar.len) mod bar.len]
  setFocus(next)
  if open:
    ui.popup = next
    ui.menuCursor = 0
    ui.subMenu = WidgetId()

proc closeMenu(ui: var WidgetUi) =
  ui.popup = WidgetId()
  ui.subMenu = WidgetId()

widget MenuTree(ui: var WidgetUi, key: string, title: string,
                items: openArray[MenuItem], height = 36'px) -> WidgetNode {.Container.}:
  emits MenuPicked
  let id = widgetId(key)
  let popKey = childId(key, "pop")
  if id notin ui.menuBar: ui.menuBar.add id
  let subKey = if ui.subMenu != WidgetId(): ui.subMenu.subLayer else: WidgetId()
  registerFocus(id, 0, popKey, subKey)

  if ui.popup == id:
    let press = ui.pressedAt()
    if press.isSome:
      let point = press.get
      if ui.over(id, point):
        ui.closeMenu()
        ui.pointerUsed = true
      elif not ui.inLayer(popKey, point) and
          not (subKey != WidgetId() and ui.inLayer(subKey, point)):
        ui.closeMenu()
  elif ui.clicked(id):
    ui.popup = id
    ui.menuCursor = -1
  if ui.popup != id and ui.popup in ui.menuBarLast and
      ui.hovered(id) and not ui.input.held:
    ui.popup = id
    ui.menuCursor = -1
    ui.subMenu = WidgetId()
    setFocus(id)

  var picked = ""
  let count = items.selectableCount
  if focused(id):
    if not ui.menuKeysDone:
      ui.menuKeysDone = true
      var kept: typeof(ui.input.keys)
      for stroke in ui.input.keys:
        let open = ui.popup == id
        var used = true
        case stroke.kind
        of Enter:
          if not open:
            ui.popup = id
            ui.menuCursor = 0
          elif ui.menuCursor >= 0:
            let at = items.selectableAt(ui.menuCursor)
            if at >= 0 and items[at].children.len == 0: picked = items[at].label
          else: ui.closeMenu()
        of Text:
          if stroke.text == " " and not open:
            ui.popup = id
            ui.menuCursor = 0
        of Down:
          if not open:
            ui.popup = id
            ui.menuCursor = 0
          elif count > 0:
            ui.menuCursor = (ui.menuCursor + 1) mod count
        of Up:
          if open and count > 0:
            ui.menuCursor = if ui.menuCursor <= 0: count - 1 else: ui.menuCursor - 1
          else: used = false
        of Escape:
          if open: ui.closeMenu() else: used = false
        of Left: ui.stepBar(id, -1, open)
        of Right: ui.stepBar(id, 1, open)
        else: used = false
        if not used: kept.add stroke
      ui.input.keys = kept
  elif ui.popup == id:
    ui.closeMenu()

  let open = ui.popup == id
  if open:
    if ui.menuCursor >= count: ui.menuCursor = count - 1
    let rows = ui.menuRows(key, items, ui.menuCursor, 0, picked)
    ui.popover(popKey, id, rows, offsetY = 4)
  if picked.len > 0:
    ui.closeMenu()
    emit MenuPicked(label: picked)
  let theme = ui.theme
  let bg = ui.animColor(widgetId(id.widgetIdLabel & "/bg"),
    if open: theme.accent elif ui.hovered(id): theme.border
    else: theme.field, parent = id)
  let ink = if open: theme.onAccent else: theme.text
  ui.gui.build:
    box(id, id = id, width = px(ui.font.textWidth(title, 16) + 24), height = height,
        shrink = 0):
      fill(bg)
      outline(ui.controlBorder(id))
      ui.textPaint(title, 16, ink)

widget Menu(ui: var WidgetUi, key: string, title: string,
            items: openArray[string], height = 36'px) -> WidgetNode {.Container.}:
  ## `MenuTree` with items given as strings (see `menuItems`).
  emits MenuPicked
  MenuTree(ui, key, title, menuItems(items), height = height)
