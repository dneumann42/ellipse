## expanded/selected are caller-owned, mutated in place (selected "" = none).
## no explicit id -> index path ("0/2/1"); explicit ids survive reordering.
## Tab rows: Up/Down move, Right expands (again: first child), Left
## collapses (again: parent), Enter/Space picks.

import std/hashes
import ./[context, label, scrollbar, tooltip]

defineEvent TreeRowPressed(nodeId: string, rowId: WidgetId, x: float32, y: float32)
defineEvent TreeActivated(nodeId: string, byPointer: bool)
defineEvent TreePicked(id: WidgetId, nodeId: string, label: string)
defineEvent TreeReordered(id: WidgetId, nodeId: string, fromIndex: int,
                          toIndex: int)

const
  treeRowHeight* = 24'f32
  treeScrollbarWidth = 9'f32
  treeScrollbarGap = 3'f32
  treeScrollbarSpace* = treeScrollbarWidth + treeScrollbarGap

type
  TreeNode* = object
    label*: string
    id*: string         ## "" = index path
    tip*: string
    children*: seq[TreeNode]

  TreeRow* = object
    nodeId*: string
    label*: string
    tip*: string
    parentId*: string   ## "" for top-level rows
    depth*: int
    hasChildren*: bool
    expanded*: bool

func treeNode*(label: string; children: openArray[TreeNode] = @[];
               id = ""; tip = ""): TreeNode =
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
  flattenTree(items, expanded, 0, "", "", result)

proc collectTreeIds(items: openArray[TreeNode]; path: string;
                    ids: var seq[string]) =
  for index, item in items:
    let here = if path.len == 0: $index else: path & "/" & $index
    let nodeId = if item.id.len > 0: item.id else: here
    ids.add nodeId
    collectTreeIds(item.children, here, ids)

func treeNodeIds*(items: openArray[TreeNode]): seq[string] =
  collectTreeIds(items, "", result)

proc collectExpandedTree(items: openArray[TreeNode]; path: string;
                         ids: var seq[string]) =
  for index, item in items:
    let here = if path.len == 0: $index else: path & "/" & $index
    let nodeId = if item.id.len > 0: item.id else: here
    if item.children.len > 0: ids.add nodeId
    collectExpandedTree(item.children, here, ids)

func expandedTreeNodes*(items: openArray[TreeNode]): seq[string] =
  collectExpandedTree(items, "", result)

type
  TreeDragState* = object
    active*: bool
    nodeId*: string
    parentId*: string
    fromIndex*: int
    targetIndex*: int
    insertAt*: int    ## flattened boundary, 0..rows.len (not a sibling index)

  TreeDragPredicate* = proc(nodeId: string): bool {.closure.}

func dragDropIndex*(rows: openArray[TreeRow]; dragParent, dragNodeId: string;
                    insertAt: int): tuple[fromIndex, toIndex: int] =
  ## toIndex = index in the list after the move (sibling indices)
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
  for index, openId in expanded:
    if openId == nodeId:
      expanded.delete(index)
      return
  expanded.add nodeId

widget Tree(key: string, items: openArray[TreeNode],
            expanded: var seq[string], selected: var string,
            scroll: var ScrollPosition, draggable: TreeDragPredicate,
            drag: var TreeDragState, visibleRows = 10,
            width = 280'f32, stableRowIds = false, fixedSelection = false) -> WidgetNode {.category = "data", Focusable, Region.}:
  ## TreePicked tracks selection changes and TreeActivated tracks actions.
  ## Fixed selection leaves the highlight caller-owned while moving focus.
  ## The caller applies TreeReordered to its own data.
  emits TreePicked
  emits TreeRowPressed
  emits TreeActivated
  emits TreeReordered
  let id = widgetId(key)
  let trackId = childId(key, "scrollbar")
  let rowHeight = treeRowHeight
  let indentStep = 14'f32
  let pageRows = max(1, visibleRows)

  # drop stale ids: a dead selection highlights nothing, dead expansion is noise
  let allIds = treeNodeIds(items)
  var kept: seq[string]
  for openId in expanded:
    if openId in allIds: kept.add openId
  expanded = kept
  if selected notin allIds: selected = ""

  var rows = visibleTreeRows(items, expanded)
  let page = pageRows.float32 * rowHeight
  let content = rows.len.float32 * rowHeight
  let priorTrack = widgetBounds(trackId).get(rect(0, 0, 0, 0))
  discard stepScroll(id, trackId,
    rect(priorTrack.x - width - treeScrollbarGap, priorTrack.y,
         width + treeScrollbarSpace, priorTrack.h),
    priorTrack, content, page, rowHeight, scroll)
  let first = int(scroll.offset / rowHeight)

  proc rowKey(index: int): WidgetId =
    childId(key, if stableRowIds: rows[index].nodeId else: $index)

  var pickedId = ""
  var pickedLabel = ""
  template pick(nodeId, label: string) =
    if not fixedSelection and selected != nodeId:
      selected = nodeId
      pickedId = nodeId
      pickedLabel = label

  template ensureVisible(index: int) =
    if index < first:
      scroll.offset = index.float32 * rowHeight
    elif index >= first + pageRows:
      scroll.offset = (index - pageRows + 1).float32 * rowHeight
    scroll.offset = clamp(scroll.offset, 0'f32, max(0'f32, content - page))

  # toggles mutate expanded here; rows re-flattened below, so it shows this frame
  let lastRow = min(first + pageRows, rows.len)
  for index in first ..< lastRow:
    let entry = rows[index]
    let rowId = rowKey(index)
    if entry.tip.len > 0:
      tooltip(rowId, entry.tip)
    registerFocus(rowId)
    noteFocusStop(rowId)
    let prior = widgetBounds(rowId).get(rect(0, 0, 0, 0))
    let twistyX = 4'f32 + entry.depth.float32 * indentStep
    let press = pressIn(rowId)
    let rowPressed = press.isSome and not pointerUsed and over(rowId, press.get)
    let onTwisty = entry.hasChildren and rowPressed and
      rect(prior.x + twistyX, prior.y, 16'f32, rowHeight).contains(press.get)
    if onTwisty:
      toggleTreeNode(expanded, entry.nodeId)
    else:
      if rowPressed:
        emit TreeRowPressed(nodeId: entry.nodeId, rowId: rowId,
          x: press.get.x, y: press.get.y)
      if not drag.active and not draggable.isNil and
          draggable(entry.nodeId) and rowPressed:
        var siblingIndex = 0
        for other in rows[0 ..< index]:
          if other.parentId == entry.parentId: inc siblingIndex
        drag = TreeDragState(active: true, nodeId: entry.nodeId,
          parentId: entry.parentId, fromIndex: siblingIndex,
          targetIndex: siblingIndex, insertAt: index)
        capture(rowId, ckMove)
      if activated(rowId):
        emit TreeActivated(nodeId: entry.nodeId, byPointer: rowPressed)
        if entry.hasChildren and fixedSelection:
          toggleTreeNode(expanded, entry.nodeId)
        else:
          pick(entry.nodeId, entry.label)
    if isFocused(rowId):
      if takeKey(Down):
        if index + 1 < rows.len:
          pick(rows[index + 1].nodeId, rows[index + 1].label)
          ensureVisible(index + 1)
          setFocus(rowKey(index + 1))
      elif takeKey(Up):
        if index > 0:
          pick(rows[index - 1].nodeId, rows[index - 1].label)
          ensureVisible(index - 1)
          setFocus(rowKey(index - 1))
      elif takeKey(Right):
        if entry.hasChildren and not entry.expanded:
          toggleTreeNode(expanded, entry.nodeId)
        elif entry.hasChildren and index + 1 < rows.len:
          pick(rows[index + 1].nodeId, rows[index + 1].label)
          ensureVisible(index + 1)
          setFocus(rowKey(index + 1))
      elif takeKey(Left):
        if entry.hasChildren and entry.expanded:
          toggleTreeNode(expanded, entry.nodeId)
        elif entry.parentId.len > 0:
          for parentIndex, parent in rows:
            if parent.nodeId == entry.parentId:
              pick(parent.nodeId, parent.label)
              ensureVisible(parentIndex)
              setFocus(rowKey(parentIndex))
              break
  if drag.active and input.held and rows.len > 0:
    let anchor = widgetBounds(rowKey(first))
      .get(rect(0, 0, width, rowHeight))
    let rel = clamp((input.pointer.y - anchor.y) / rowHeight,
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
  if drag.active and input.pointerReleased().isSome:
    if drag.targetIndex != drag.fromIndex:
      emit TreeReordered(id: id, nodeId: drag.nodeId,
                         fromIndex: drag.fromIndex,
                         toIndex: drag.targetIndex)
    drag.active = false
  rows = visibleTreeRows(items, expanded)

  if pickedId.len > 0:
    emit TreePicked(id: id, nodeId: pickedId, label: pickedLabel)

  let shownContent = rows.len.float32 * rowHeight
  scroll.offset = clamp(scroll.offset, 0'f32, max(0'f32, shownContent - page))
  ## slice by the spring display offset, unclamped like region
  ## scrollers (placement clamps shown to [-page, content]): the
  ## first visible row shrinks by the sub-row fraction, overscroll
  ## past the top stretches it (rubber-band pull) and past the end
  ## renders the empty filler. One extra row renders at the bottom;
  ## the root row's OvClip makes the region clip equal its bounds,
  ## so partial-row glyphs clip at the viewport edges instead of
  ## spilling into the gaps around the pane
  let shownOff = clamp(scroll.shownOffset, -page, shownContent)
  var firstShown = int(shownOff / rowHeight)
  var frac = shownOff - firstShown.float32 * rowHeight
  if firstShown < 0:
    firstShown = 0
    frac = shownOff
  let shownLast = min(firstShown + pageRows + 1, rows.len)
  var body: seq[WidgetNode]
  for index in firstShown ..< shownLast:
    let entry = rows[index]
    let rowId = rowKey(index)
    let isSelected = selected == entry.nodeId
    let isFocused = isFocused(rowId)
    let theme = theme
    let shade = if isSelected: lerp(theme.panel, theme.accent, 0.18'f32)
                elif visualState(rowId) == wsDepressed:
                  withAlpha(theme.accent, 0.4'f32)
                elif hovered(rowId): theme.border
                else: theme.panel  ## opaque rows: no see-through to the window
    let ink = if isSelected: theme.accent else: theme.text
    let twistyX = 4'f32 + entry.depth.float32 * indentStep
    let textX = twistyX + 16'f32
    let rowH = if index == firstShown: rowHeight - frac else: rowHeight
    let node = currentUi().gui.build:
      box(rowId, id = rowId, width = px(width), height = px(rowH),
          shrink = 0):
        if shade.a > 0.004'f32:
          fill(shade)
        if isFocused or entry.nodeId == dragNodeId:
          outline(theme.accent)
        if index == dragInsertAt:
          PaintRect(fill: theme.accent,
                    area: localArea(rect(0'f32, -1'f32, width, 2'f32)))
        if index == rows.len - 1 and dragInsertAt == rows.len:
          PaintRect(fill: theme.accent,
                    area: localArea(rect(0'f32, rowH - 1'f32,
                                         width, 2'f32)))
        if entry.hasChildren:
          PaintTriangle(
            corners: (if entry.expanded:
                        [vec2(0, 0), vec2(1, 0), vec2(0.5, 1)]
                      else:
                        [vec2(0, 0), vec2(0, 1), vec2(1, 0.5)]),
            triangleColor: theme.muted,
            area: DrawArea(x: 0, y: 0.5, width: 0, height: 0,
                           offsetX: twistyX + 3'f32, offsetY: -3'f32,
                           offsetWidth: 7'f32, offsetHeight: 6'f32))
        textPaint(entry.label, controlTextSize, ink, insetArea(textX, 0, 8, 0))
    body.add node
  if body.len == 0:
    if rows.len == 0:
      body.add Label( "No nodes to display.", muted = true)
    else:
      let empty = currentUi().gui.build:
        box(WidgetId(), width = px(width), height = page):
          fill(theme.panel, 0)
      body.add empty
  let current = scroll
  let theme = theme
  let bar = CustomDraw(signature: hash((current.shownOffset, shownContent, page)),
    paint: proc(artist: Artist2D; bounds: Rect; options: DrawOptions) =
      artist.scrollbarPaint(bounds, shownContent, page, current, theme))
  let track = currentUi().gui.build:
    box(trackId, id = trackId, width = px(treeScrollbarWidth), height = px(page), shrink = 0):
      bar
  row([column(body, gap = 0'px, height = px(page), overflowY = OvClip), track], gap = px(treeScrollbarGap), align = AlignStart, overflowY = OvClip)