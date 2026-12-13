## Collapsible outline tree over caller-owned TreeNode data.
##
## Expansion and selection live with the caller, like DataTable's sort
## and scroll state: pass `expanded` (ids of the nodes currently open)
## and `selected` (id of the highlighted node, "" for none) and both are
## mutated in place when the user expands, collapses or picks a row.
## A node without an explicit `id` is identified by its index path
## ("0/2/1"), so plain label-built trees work, but explicit ids survive
## reordering. Rows are Tab stops: Up/Down move the selection, Right
## expands (again: selects the first child), Left collapses (again:
## selects the parent), Enter/Space picks.

import ./[context, label, scrollbar, tooltip]

defineEvent TreePicked(id: WidgetId, nodeId: string, label: string)
defineEvent TreeReordered(id: WidgetId, nodeId: string, fromIndex: int,
                          toIndex: int)

type
  TreeNode* = object
    label*: string
    id*: string         ## stable identity; "" derives the index path
    tip*: string        ## hover tooltip for the row; "" for none
    children*: seq[TreeNode]

  TreeRow* = object
    ## One visible row of a flattened tree (see visibleTreeRows).
    nodeId*: string
    label*: string
    tip*: string
    parentId*: string   ## "" for top-level rows
    depth*: int
    hasChildren*: bool
    expanded*: bool

func treeNode*(label: string; children: openArray[TreeNode] = @[];
               id = ""; tip = ""): TreeNode =
  ## A branch (or leaf, with a chain around @[]).
  TreeNode(label: label, id: id, tip: tip, children: @children)

func treeLeaf*(label: string; id = ""; tip = ""): TreeNode =
  TreeNode(label: label, id: id, tip: tip)

proc flattenTree(items: openArray[TreeNode]; expanded: openArray[string];
                 depth: int; path, parentId: string;
                 rows: var seq[TreeRow]) =
  for index, item in items:
    let here = if path.len == 0: $index else: path & "/" & $index
    let nodeId = if item.id.len > 0: item.id else: here
    let open = item.children.len > 0 and nodeId in expanded
    rows.add TreeRow(nodeId: nodeId, label: item.label, tip: item.tip,
                     parentId: parentId, depth: depth,
                     hasChildren: item.children.len > 0, expanded: open)
    if open:
      flattenTree(item.children, expanded, depth + 1, here, nodeId, rows)

func visibleTreeRows*(items: openArray[TreeNode];
                      expanded: openArray[string]): seq[TreeRow] =
  ## The rows a tree shows for `expanded`: every node whose ancestors
  ## are all expanded, in display order.
  flattenTree(items, expanded, 0, "", "", result)

proc collectTreeIds(items: openArray[TreeNode]; path: string;
                    ids: var seq[string]) =
  for index, item in items:
    let here = if path.len == 0: $index else: path & "/" & $index
    let nodeId = if item.id.len > 0: item.id else: here
    ids.add nodeId
    collectTreeIds(item.children, here, ids)

func treeNodeIds*(items: openArray[TreeNode]): seq[string] =
  ## Every node id in `items`, pre-order (explicit ids or index paths).
  collectTreeIds(items, "", result)

proc collectExpandedTree(items: openArray[TreeNode]; path: string;
                         ids: var seq[string]) =
  for index, item in items:
    let here = if path.len == 0: $index else: path & "/" & $index
    let nodeId = if item.id.len > 0: item.id else: here
    if item.children.len > 0: ids.add nodeId
    collectExpandedTree(item.children, here, ids)

func expandedTreeNodes*(items: openArray[TreeNode]): seq[string] =
  ## The expanded state for a fully open tree: every branch id.
  collectExpandedTree(items, "", result)

type
  TreeDragState* = object
    ## Caller-owned drag state for `Tree` (see `draggable`).
    active*: bool
    nodeId*: string
    parentId*: string
    fromIndex*: int   ## dragged row's index among its siblings
    targetIndex*: int ## drop index among siblings, in the new order
    insertAt*: int    ## flattened boundary row index 0 .. rows.len

  TreeDragPredicate* = proc(nodeId: string): bool {.closure.}
    ## Decides whether a row may be drag-reordered.

func dragDropIndex*(rows: openArray[TreeRow]; dragParent, dragNodeId: string;
                    insertAt: int): tuple[fromIndex, toIndex: int] =
  ## Sibling indices for dropping `dragNodeId` at flattened boundary
  ## `insertAt`: `toIndex` is the index in the list after the move.
  var fromIndex = 0
  var sibCount = 0
  var beforeBoundary = 0
  for index, entry in rows:
    if entry.parentId == dragParent:
      if entry.nodeId == dragNodeId: fromIndex = sibCount
      if index < insertAt: inc beforeBoundary
      inc sibCount
  result.fromIndex = fromIndex
  result.toIndex = clamp(if fromIndex < beforeBoundary:
                           beforeBoundary - 1
                         else:
                           beforeBoundary,
                         0, max(0, sibCount - 1))

func toggleTreeNode*(expanded: var seq[string]; nodeId: string) =
  ## Open nodeId if closed, close it if open.
  for index, openId in expanded:
    if openId == nodeId:
      expanded.delete(index)
      return
  expanded.add nodeId

widget Tree(ui: var WidgetUi, key: string, items: openArray[TreeNode],
            expanded: var seq[string], selected: var string,
            scroll: var ScrollPosition, draggable: TreeDragPredicate,
            drag: var TreeDragState, visibleRows = 10,
            width = 280'f32) -> WidgetNode {.Focusable.}:
  ## A collapsible tree: click a twisty to open/close a branch, click a
  ## row (or focus it and press Enter) to select it. Emits
  ## TreePicked(id, nodeId, label) when the selection changes. With
  ## `draggable` given, pressing a draggable row and dragging reorders
  ## it among its siblings and emits TreeReordered(id, nodeId,
  ## fromIndex, toIndex); the caller owns the data and does the move.
  emits TreePicked
  emits TreeReordered
  let id = widgetId(key)
  let trackId = childId(key, "scrollbar")
  let rowHeight = 30'f32
  let indentStep = 18'f32
  let pageRows = max(1, visibleRows)

  # Prune ids no longer in the data: a stale selection would
  # highlight nothing and a stale expansion is noise.
  let allIds = treeNodeIds(items)
  var kept: seq[string]
  for openId in expanded:
    if openId in allIds: kept.add openId
  expanded = kept
  if selected notin allIds: selected = ""

  var rows = visibleTreeRows(items, expanded)
  let page = pageRows.float32 * rowHeight
  let content = rows.len.float32 * rowHeight
  let priorTrack = ui.gui.widgetBounds(trackId).get(rect(0, 0, 0, 0))
  let wheel = ui.takeWheel(rect(priorTrack.x - width - 4'f32, priorTrack.y,
                                width + 13'f32, priorTrack.h))
  scroll.offset -= wheel.y * rowHeight
  ui.scrollbar(trackId, priorTrack, content, page, scroll)
  scroll.offset = clamp(scroll.offset, 0'f32, max(0'f32, content - page))
  let first = int(scroll.offset / rowHeight)

  var pickedId = ""
  var pickedLabel = ""
  template pick(nodeId, label: string) =
    if selected != nodeId:
      selected = nodeId
      pickedId = nodeId
      pickedLabel = label

  template ensureVisible(index: int) =
    if index < first:
      scroll.offset = index.float32 * rowHeight
    elif index >= first + pageRows:
      scroll.offset = (index - pageRows + 1).float32 * rowHeight
    scroll.offset = clamp(scroll.offset, 0'f32, max(0'f32, content - page))

  # Mouse and keyboard over the rows in the window this frame. Toggles
  # mutate `expanded` here; the rows are re-flattened for drawing below,
  # so an expansion shows in the same frame it is clicked.
  let lastRow = min(first + pageRows, rows.len)
  for index in first ..< lastRow:
    let entry = rows[index]
    let rowId = childId(key, $index)
    if entry.tip.len > 0:
      ui.tooltip(rowId, entry.tip)
    registerFocus(rowId)
    ui.noteFocusStop(rowId)
    let prior = ui.gui.widgetBounds(rowId).get(rect(0, 0, 0, 0))
    let twistyX = 10'f32 + entry.depth.float32 * indentStep
    let onTwisty = entry.hasChildren and
      ui.pressIn(rowId, rect(prior.x + twistyX, prior.y, 22'f32,
                             rowHeight)).isSome
    if onTwisty:
      toggleTreeNode(expanded, entry.nodeId)
    else:
      if not drag.active and not draggable.isNil and
          draggable(entry.nodeId) and ui.pressIn(rowId).isSome:
        var siblingIndex = 0
        for other in rows[0 ..< index]:
          if other.parentId == entry.parentId: inc siblingIndex
        drag = TreeDragState(active: true, nodeId: entry.nodeId,
          parentId: entry.parentId, fromIndex: siblingIndex,
          targetIndex: siblingIndex, insertAt: index)
        ui.capture(rowId)
      if ui.activated(rowId):
        pick(entry.nodeId, entry.label)
    if ui.focused(rowId):
      if ui.takeKey(Down):
        if index + 1 < rows.len:
          pick(rows[index + 1].nodeId, rows[index + 1].label)
          ensureVisible(index + 1)
          setFocus(childId(key, $(index + 1)))
      elif ui.takeKey(Up):
        if index > 0:
          pick(rows[index - 1].nodeId, rows[index - 1].label)
          ensureVisible(index - 1)
          setFocus(childId(key, $(index - 1)))
      elif ui.takeKey(Right):
        if entry.hasChildren and not entry.expanded:
          toggleTreeNode(expanded, entry.nodeId)
        elif entry.hasChildren and index + 1 < rows.len:
          pick(rows[index + 1].nodeId, rows[index + 1].label)
          ensureVisible(index + 1)
          setFocus(childId(key, $(index + 1)))
      elif ui.takeKey(Left):
        if entry.hasChildren and entry.expanded:
          toggleTreeNode(expanded, entry.nodeId)
        elif entry.parentId.len > 0:
          for parentIndex, parent in rows:
            if parent.nodeId == entry.parentId:
              pick(parent.nodeId, parent.label)
              ensureVisible(parentIndex)
              setFocus(childId(key, $parentIndex))
              break
  if drag.active and ui.input.held and rows.len > 0:
    let anchor = ui.gui.widgetBounds(childId(key, $first))
      .get(rect(0, 0, width, rowHeight))
    let rel = clamp((ui.input.pointer.y - anchor.y) / rowHeight,
                    -0.5'f32, pageRows.float32 + 0.5'f32)
    var insertAt = clamp(first + int(rel + 0.5'f32), 0, rows.len)
    var sibFirst = rows.len
    var sibLast = -1
    for index, entry in rows:
      if entry.parentId == drag.parentId:
        sibFirst = min(sibFirst, index)
        sibLast = index
    if sibLast >= 0:
      insertAt = clamp(insertAt, sibFirst, sibLast + 1)
      drag.insertAt = insertAt
      drag.targetIndex = dragDropIndex(rows, drag.parentId, drag.nodeId,
                                       insertAt).toIndex
  let dragInsertAt = if drag.active: drag.insertAt else: -1
  let dragNodeId = if drag.active: drag.nodeId else: ""
  if drag.active and ui.input.pointerReleased().isSome:
    if drag.targetIndex != drag.fromIndex:
      emit TreeReordered(id: id, nodeId: drag.nodeId,
                         fromIndex: drag.fromIndex,
                         toIndex: drag.targetIndex)
    drag.active = false
  rows = visibleTreeRows(items, expanded)

  if pickedId.len > 0:
    emit TreePicked(id: id, nodeId: pickedId, label: pickedLabel)

  let firstShown = int(scroll.offset / rowHeight)
  let shownLast = min(firstShown + pageRows, rows.len)
  var body: seq[WidgetNode]
  for index in firstShown ..< shownLast:
    let entry = rows[index]
    let rowId = childId(key, $index)
    let isSelected = selected == entry.nodeId
    let isFocused = ui.focused(rowId)
    let theme = ui.theme
    let shade = if isSelected: theme.accent
                elif ui.hovered(rowId): theme.border
                else: theme.panel  ## opaque rows: no see-through to the window
    let ink = if isSelected: theme.onAccent else: theme.text
    let twistyX = 10'f32 + entry.depth.float32 * indentStep
    let textX = twistyX + 22'f32
    let node = ui.gui.build:
      box(rowId, id = rowId, width = px(width), height = px(rowHeight),
          shrink = 0):
        if shade.a > 0.004'f32:
          fill(shade, 4)
        if isFocused or entry.nodeId == dragNodeId:
          outline(theme.accent)
        if index == dragInsertAt:
          PaintRect(fill: theme.accent,
                    area: localArea(rect(0'f32, -1'f32, width, 2'f32)))
        if index == rows.len - 1 and dragInsertAt == rows.len:
          PaintRect(fill: theme.accent,
                    area: localArea(rect(0'f32, rowHeight - 1'f32,
                                         width, 2'f32)))
        if entry.hasChildren:
          PaintTriangle(
            corners: (if entry.expanded:
                        [vec2(0, 0), vec2(1, 0), vec2(0.5, 1)]
                      else:
                        [vec2(0, 0), vec2(0, 1), vec2(1, 0.5)]),
            triangleColor: theme.muted,
            area: DrawArea(x: 0, y: 0.5, width: 0, height: 0,
                           offsetX: twistyX + 5'f32, offsetY: -4'f32,
                           offsetWidth: 10'f32, offsetHeight: 8'f32))
        ui.textPaint(entry.label, 15, ink, insetArea(textX, 0, 8, 0))
    body.add node
  if body.len == 0:
    if rows.len == 0:
      body.add Label(ui, "No nodes to display.", muted = true)
    else:
      let empty = ui.gui.build:
        box(WidgetId(), width = px(width), height = page):
          fill(ui.theme.panel, 0)
      body.add empty
  let current = scroll
  let theme = ui.theme
  let bar = CustomDraw(paint: proc(artist: Artist2D; bounds: Rect;
      options: DrawOptions) =
    artist.scrollbarPaint(bounds, content, page, current, theme))
  let track = ui.gui.build:
    box(trackId, id = trackId, width = 9'px, height = px(page), shrink = 0):
      bar
  row([column(body, gap = 0'px), track], gap = 4'px, align = AlignStart)