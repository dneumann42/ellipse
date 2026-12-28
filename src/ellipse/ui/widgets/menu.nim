## keys: Enter/Space/Down open a focused menu; Up/Down move, Enter picks,
## Escape closes, Left/Right step to the neighbouring menu (stays open).
## click off or focus leaving closes; hover a sibling trigger to switch.
## submenus open on row hover, and stay open while the pointer is in them.

import std/[hashes, macros, strutils, tables]
import ./[context, popover, scrollView, tooltip]
import ../runtime/scrolling

type
  MenuTrigger* = enum
    Button, Text ## Text: bare title text, accent underline while open
  MenuItem* = object
    label*, shortcut*: string
    id*: string ## action id reported instead of label when picked ("" = label)
    tip*: string ## tooltip shown while this row is hovered ("" = none)
    separator*: bool
    enabled*: bool
    children*: seq[MenuItem]

func menuItem*(label: string; shortcut = ""; enabled = true;
              id = ""; tip = ""): MenuItem =
  MenuItem(label: label, shortcut: shortcut, enabled: enabled, id: id,
           tip: tip)

macro subMenu*(args: varargs[untyped]): untyped =
  ## subMenu(label, children), or subMenu(label): with a block of items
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
  ## "-" = separator, "Label\tCtrl+S" = row + shortcut hint
  for entry in labels:
    if entry == "-":
      result.add menuSeparator()
    else:
      let parts = entry.split('\t', maxsplit = 1)
      result.add menuItem(parts[0], if parts.len > 1: parts[1] else: "")

const
  RowHeight = 30'f32
  SeparatorHeight = 9'f32
  TextSize = 15'f32

var
  menuScrolls: Table[string, ScrollPosition]
  menuScrollCursors: Table[string, int]

func selectable(item: MenuItem): bool = not item.separator and item.enabled

proc rowsWidth(ui: WidgetUi; items: openArray[MenuItem]): float32 =
  result = 200
  for item in items:
    var w = ui.font.textWidth(item.label, TextSize) + 44
    if item.shortcut.len > 0: w += ui.font.textWidth(item.shortcut, 13) + 28
    result = max(result, w)

proc subLayer(row: WidgetId): WidgetId = widgetId(row.widgetIdLabel & "/pop")

proc menuRows(ui: var WidgetUi; key: string; items: openArray[MenuItem];
              cursor, depth: int; picked: var string;
              rowWidth = -1'f32): WidgetNode =
  ## child popover overlaps its row by 2px so the pointer's path into
  ## it stays inside a panel (else the submenu would close mid-travel)
  var contentHeight = 0'f32
  for item in items:
    contentHeight += (if item.separator: SeparatorHeight else: RowHeight) + 2'f32
  if items.len > 0:
    contentHeight -= 2'f32
  let maxHeight = max(RowHeight, ui.viewport().h - 20'f32)
  if rowWidth < 0 and contentHeight > maxHeight:
    let scrollWidth = ui.rowsWidth(items) - ScrollbarWidth - ScrollbarGap
    if key notin menuScrolls:
      menuScrolls[key] = ScrollPosition()
    let lastCursor = menuScrollCursors.getOrDefault(key, -2)
    if cursor != lastCursor:
      if cursor < 0:
        menuScrolls[key].offset = 0
      else:
        var top = 0'f32
        var selectableIndex = -1
        for item in items:
          if item.selectable:
            inc selectableIndex
          if selectableIndex == cursor:
            break
          top += (if item.separator: SeparatorHeight else: RowHeight) + 2'f32
        menuScrolls[key].offset = clamp(top - (maxHeight - RowHeight) / 2,
          0'f32, max(0'f32, contentHeight - maxHeight))
      menuScrollCursors[key] = cursor
    let uiRef = addr ui
    let pickedRef = addr picked
    let itemsCopy = @items
    let content = proc(): WidgetNode =
      uiRef[].menuRows(key, itemsCopy, cursor, depth, pickedRef[], scrollWidth)
    return ScrollView(childId(key, "scroll"), scrollWidth, maxHeight,
      contentHeight, menuScrolls[key], content)
  let width = if rowWidth > 0: rowWidth else: ui.rowsWidth(items)
  var rows: seq[WidgetNode]
  var selectableIndex = -1
  for i, item in items:
    if item.separator:
      let theme = ui.theme
      let node = ui.build:
        box(WidgetId(), width = px(width), height = px(SeparatorHeight)):
          PaintLine(lineFrom: vec2(0, 0.5), lineTo: vec2(1, 0.5),
                    lineColor: theme.border)
      rows.add node
      continue
    if item.enabled: inc selectableIndex
    let rowId = childId(key, $i)
    if item.tip.len > 0: ui.tooltip(rowId, item.tip)
    if item.enabled: ui.noteCursor(rowId, CursorKind.Pointer)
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
      picked = if item.id.len > 0: item.id else: item.label
    let vst = ui.visualState(rowId, item.enabled)
    let theme = ui.theme
    let ink = if not item.enabled or vst == WidgetState.Disabled: theme.muted
              elif highlighted: theme.onAccent else: theme.text
    let hint = if highlighted: theme.onAccent else: theme.muted
    let marker = if item.children.len > 0: "›" else: item.shortcut
    let markerSize = if item.children.len > 0: 17'f32 else: 13'f32
    let markerWidth = ui.font.textWidth(marker, markerSize)
    let hl = ui.animColor(widgetId(rowId.widgetIdLabel & "/hl"),
      if vst == WidgetState.Depressed: shade(theme.accent, 0.65'f32)
      elif highlighted: theme.accent
      else: color(theme.accent.r, theme.accent.g, theme.accent.b, 0),
      parent = rowId)
    let node = ui.build:
      box(rowId, id = rowId, width = px(width), height = px(RowHeight)):
        if hl.a > 0.004'f32:
          fill(hl, 5)
        ui.textPaint(item.label, TextSize, ink, insetArea(12, 0, 12, 0))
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

widget MenuTree(key: string, title: string,
                items: openArray[MenuItem], height = 36'px,
                icon = IconGlyph(Rune(0)), trigger = MenuTrigger.Button) -> WidgetNode {.category = "navigation", Container, Region.}:
  ## icon set: square title box painting the glyph instead of the
  ## title text (title becomes the tooltip)
  ## trigger MenuTrigger.Text: no fill or outline; the title stays in theme.text
  ## and an underline marks the hovered (muted) or open/pressed (accent)
  ## trigger instead of a filled box
  emits MenuPicked
  let id = widgetId(key)
  let popKey = childId(key, "pop")
  if id notin menuBar(): menuBar().add id
  let subKey = if currentSubMenu() != WidgetId(): currentSubMenu().subLayer else: WidgetId()
  registerFocus(id, 0, popKey, subKey)
  noteCursor(id, CursorKind.Pointer)

  if currentPopup() == id:
    let press = pressedAt()
    if press.isSome:
      let point = press.get
      if over(id, point):
        closeMenu(currentUi(), )
        pointerUsed = true
      elif not inLayer(popKey, point) and
          not (subKey != WidgetId() and inLayer(subKey, point)):
        closeMenu(currentUi(), )
  elif clicked(id):
    setCurrentPopup(id)
    setCurrentMenuCursor(-1)
  if currentPopup() != id and currentPopup() in menuBarLast() and
      hovered(id) and not input.held:
    setCurrentPopup(id)
    setCurrentMenuCursor(-1)
    setCurrentSubMenu(WidgetId())
    setFocus(id)

  var picked = ""
  let count = items.selectableCount
  if focused(id):
    if not menuKeysDone:
      menuKeysDone = true
      var kept: typeof(input.keys)
      for stroke in input.keys:
        let open = currentPopup() == id
        var used = true
        case stroke
        of Enter:
          if not open:
            setCurrentPopup(id)
            setCurrentMenuCursor(0)
          elif currentMenuCursor() >= 0:
            let at = items.selectableAt(currentMenuCursor())
            if at >= 0 and items[at].children.len == 0:
              picked = if items[at].id.len > 0: items[at].id else: items[at].label
          else: closeMenu(currentUi(), )
        of Text(text):
          if text == " " and not open:
            setCurrentPopup(id)
            setCurrentMenuCursor(0)
        of Down:
          if not open:
            setCurrentPopup(id)
            setCurrentMenuCursor(0)
          elif count > 0:
            setCurrentMenuCursor((currentMenuCursor() + 1) mod count)
        of Up:
          if open and count > 0:
            setCurrentMenuCursor(if currentMenuCursor() <= 0: count - 1 else: currentMenuCursor() - 1)
          else: used = false
        of Escape:
          if open: closeMenu(currentUi(), ) else: used = false
        of Left: stepBar(currentUi(), id, -1, open)
        of Right: stepBar(currentUi(), id, 1, open)
        else: used = false
        if not used: kept.add stroke
      input.keys = kept
  elif currentPopup() == id:
    closeMenu(currentUi(), )

  let open = currentPopup() == id
  if open:
    if currentMenuCursor() >= count: setCurrentMenuCursor(count - 1)
    let rows = menuRows(currentUi(), key, items, currentMenuCursor(), 0, picked)
    popover(popKey, id, rows, offsetY = 4)
  if picked.len > 0:
    closeMenu(currentUi(), )
    emit MenuPicked(label: picked)
  let theme = theme
  let vst = visualState(id)
  let textTrigger = trigger == MenuTrigger.Text
  let bg = if textTrigger: theme.field else: animColor(widgetId(id.widgetIdLabel & "/bg"),
    if vst == WidgetState.Disabled: withAlpha(theme.field, 0.45'f32)
    elif open: theme.accent
    elif vst == WidgetState.Depressed: shade(theme.field, 0.72'f32)
    elif hovered(id): theme.border
    else: theme.field, parent = id)
  let inkTarget = if vst == WidgetState.Disabled: theme.muted
                  elif open and not textTrigger: theme.onAccent
                  else: theme.text
  let ink = if vst == WidgetState.Disabled: theme.muted
            else: animColor(widgetId(id.widgetIdLabel & "/ink"), inkTarget, parent = id)
  let underlineActive = textTrigger and (open or vst == WidgetState.Depressed)
  let underlineHinted = textTrigger and not underlineActive and
                          (hovered(id) or focused(id))
  let hasIcon = icon != IconGlyph(Rune(0))
  let font = currentUi().font
  let iconCmd = CustomDraw(
    signature: hash((Rune(icon), ink.r, ink.g, ink.b, ink.a)),
    paint: proc(artist: Artist2D; bounds: bumpy.Rect; options: DrawOptions) =
      let inner = bumpy.rect(bounds.x + 6'f32, bounds.y + 6'f32,
        max(bounds.w - 12'f32, 0'f32), max(bounds.h - 12'f32, 0'f32))
      font.drawIcon(artist, icon, inner, ink))
  let triggerHeight = max(1'f32, lengthPx(height, viewport().h))
  let triggerWidth = if hasIcon: triggerHeight
                       else: textWidth(title, 16) + 24
  let underlineY = (triggerHeight - 5) / triggerHeight
  let underlineFrom = if triggerWidth > 24: 12 / triggerWidth else: 0'f32
  let underlineTo = if triggerWidth > 24: (triggerWidth - 12) / triggerWidth else: 1'f32
  let node = currentUi().gui.build:
    box(id, id = id,
      width = if hasIcon: height else: px(textWidth(title, 16) + 24),
      height = height, shrink = 0):
      if not textTrigger:
        fill(bg)
        outline(controlBorder(id))
      if hasIcon:
        iconCmd
      else:
        textPaint(title, 16, ink)
      if underlineActive:
        PaintLine(lineFrom: vec2(underlineFrom, underlineY),
                  lineTo: vec2(underlineTo, underlineY),
                  lineColor: theme.accent, lineThickness: 2)
      elif underlineHinted:
        PaintLine(lineFrom: vec2(underlineFrom, underlineY),
                  lineTo: vec2(underlineTo, underlineY),
                  lineColor: theme.muted, lineThickness: 2)
  if hasIcon:
    node.tip(title)
  else:
    node

widget Menu(key: string, title: string,
            items: openArray[string], height = 36'px,
            icon = IconGlyph(Rune(0)), trigger = MenuTrigger.Button) -> WidgetNode {.category = "navigation", Container, Region.}:
  emits MenuPicked
  MenuTree( key, title, menuItems(items), height = height, icon = icon,
            trigger = trigger)
