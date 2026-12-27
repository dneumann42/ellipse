## expanded/selected are caller-owned, mutated in place (selected "" = none).
## no explicit id -> index path ("0/2/1"); explicit ids survive reordering.
## Tab rows: Up/Down move, Right expands (again: first child), Left
## collapses (again: parent), Enter/Space picks.

import std/[math, sets, tables]

import chroma

import ./[context, dragPreview, label, regions, scrollbar, tooltip]

defineEvent TreeRowPressed(nodeId: string, rowId: WidgetId, x: float32, y: float32)
defineEvent TreeActivated(nodeId: string, byPointer: bool)
defineEvent TreeButtonPressed(nodeId: string)
defineEvent TreePicked(id: WidgetId, nodeId: string, label: string)
defineEvent TreeReordered(id: WidgetId, nodeId: string, fromIndex: int,
                          toIndex: int)
defineEvent TreeDroppedOn(id: WidgetId, nodeId: string, targetId: string)

const
  TreeRowHeight* = 24'f32
  TreeScrollbarSpace* = ScrollbarWidth + ScrollbarGap
  TreeButtonWidth* = 22'f32
  TreeButtonHeight* = 18'f32
  TreeButtonMargin* = 4'f32

type
  TreeNode* = object
    label*: string
    id*: string         ## "" = index path
    tip*: string
    button*: string     ## trailing row-action button label, "" = none
    buttonTip*: string
    accent*: Color      ## twisty + label tint; alpha 0 = theme default
    children*: seq[TreeNode]

  TreeRow* = object
    nodeId*: string
    label*: string
    tip*: string
    button*: string
    buttonTip*: string
    accent*: Color
    parentId*: string   ## "" for top-level rows
    depth*: int
    hasChildren*: bool
    expanded*: bool

func treeNode*(label: string; children: openArray[TreeNode] = @[];
               id = ""; tip = ""; button = ""; buttonTip = "";
               accent = Color()): TreeNode =
  TreeNode(label: label, id: id, tip: tip, button: button,
           buttonTip: buttonTip, accent: accent, children: @children)

func treeLeaf*(label: string; id = ""; tip = ""; button = "";
              buttonTip = ""; accent = Color()): TreeNode =
  TreeNode(label: label, id: id, tip: tip, button: button,
           buttonTip: buttonTip, accent: accent)

proc flattenTree(items: openArray[TreeNode]; expanded: openArray[string];
                 depth: int; path, parentId: string;
                 rows: var seq[TreeRow]) =
  for index, item in items:
    let here = if path.len == 0: $index else: path & "/" & $index
    let nodeId = if item.id.len > 0: item.id else: here
    let open = item.children.len > 0 and nodeId in expanded
    rows.add TreeRow(nodeId: nodeId, label: item.label, tip: item.tip,
                     button: item.button, buttonTip: item.buttonTip,
                     accent: item.accent,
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
    buttonNode*: string ## row whose button was pressed; its release
                        ## click is consumed, not treated as a pick
    insertAt*: int    ## flattened boundary, 0..rows.len (not a sibling index)
    source: WidgetId
    label: string
    origin: Vec2
    marker: Animated[float32]
    preview: DragPreview
    seenRows: bool
    previousRows: HashSet[string]
    entrances: Table[string, Animated[float32]]

  TreeDragPredicate* = proc(nodeId: string): bool {.closure.}
  TreeDropPredicate* = proc(nodeId, targetId: string): bool {.closure.}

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

func treeTwisty(turn: float32): array[3, Vec2] =
  let angle = turn * (PI.float32 / 2)
  let x = cos(angle)
  let y = sin(angle)
  let center = vec2(0.5, 0.5)
  for i, corner in [vec2(-0.5, -0.5), vec2(-0.5, 0.5), vec2(0.5, 0)]:
    result[i] = center + vec2(corner.x * x - corner.y * y, corner.x * y + corner.y * x)

widget Tree(key: string, items: openArray[TreeNode],
            expanded: var seq[string], selected: var string,
            scroll: var ScrollPosition, draggable: TreeDragPredicate,
            drag: var TreeDragState, visibleRows = 10,
            width = 280'f32, stableRowIds = false, fixedSelection = false,
            dropTarget = "", acceptDrop = TreeDropPredicate(nil),
            tooltips = true) -> WidgetNode {.category = "data", Focusable, Region.}:
  ## TreePicked tracks selection changes and TreeActivated tracks actions.
  ## Fixed selection leaves the highlight caller-owned while moving focus.
  ## The caller applies TreeReordered to its own data. dropTarget highlights
  ## a node ID when an application-owned drag is over the tree. With
  ## acceptDrop, the middle of a row can also receive TreeDroppedOn.
  ## tooltips=false registers no row/twisty/button tips at all.
  emits TreePicked
  emits TreeRowPressed
  emits TreeActivated
  emits TreeButtonPressed
  emits TreeReordered
  emits TreeDroppedOn
  var ui = currentUi()
  let id = widgetId(key)
  let trackId = childId(key, "scrollbar")
  let RowHeight = TreeRowHeight
  let indentStep = 14'f32
  let PageRows = max(1, visibleRows)

  # drop stale ids: a dead selection highlights nothing, dead expansion is noise
  let allIds = treeNodeIds(items)
  var kept: seq[string]
  for openId in expanded:
    if openId in allIds: kept.add openId
  expanded = kept
  if selected notin allIds: selected = ""

  var rows = visibleTreeRows(items, expanded)
  let page = PageRows.float32 * RowHeight
  let content = rows.len.float32 * RowHeight
  let viewId = childId(key, "viewport")
  let previous = scrollWindowOffset(viewId, trackId, content, page, scroll)
  let visibleRows = visibleItems(previous, page, RowHeight, rows.len)
  let first = visibleRows.a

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
      scroll.offset = index.float32 * RowHeight
    elif index >= first + PageRows:
      scroll.offset = (index - PageRows + 1).float32 * RowHeight
    scroll.offset = clamp(scroll.offset, 0'f32, max(0'f32, content - page))

  # toggles mutate expanded here; rows re-flattened below, so it shows this frame
  for index in visibleRows:
    let entry = rows[index]
    let rowId = rowKey(index)
    if tooltips and entry.tip.len > 0:
      tooltip(rowId, entry.tip)
    registerFocus(rowId)
    noteFocusStop(rowId)
    let prior = widgetBounds(rowId).get(rect(0, 0, 0, 0))
    let twistyX = 4'f32 + entry.depth.float32 * indentStep
    if tooltips and entry.hasChildren:
      tooltipRect(rowId, childId(rowId.widgetIdLabel, "toggle"),
        rect(prior.x + twistyX, prior.y, 16'f32, RowHeight),
        if entry.expanded: "Collapse" else: "Expand")
    let buttonRect = rect(prior.x + width - TreeButtonMargin - TreeButtonWidth,
      prior.y + (RowHeight - TreeButtonHeight) / 2,
      TreeButtonWidth, TreeButtonHeight)
    if tooltips and entry.buttonTip.len > 0:
      tooltipRect(rowId, childId(rowId.widgetIdLabel, "button"),
                  buttonRect, entry.buttonTip)
    let press = pressIn(rowId)
    let rowPressed = press.isSome and not pointerUsed
    let onTwisty = entry.hasChildren and rowPressed and
      rect(prior.x + twistyX, prior.y, 16'f32, RowHeight).contains(press.get)
    let onButton = entry.button.len > 0 and rowPressed and
      buttonRect.contains(press.get)
    if onButton:
      drag.buttonNode = entry.nodeId
      emit TreeButtonPressed(nodeId: entry.nodeId)
    elif onTwisty:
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
        drag.active = true
        drag.nodeId = entry.nodeId
        drag.parentId = entry.parentId
        drag.fromIndex = siblingIndex
        drag.targetIndex = siblingIndex
        drag.insertAt = index
        drag.source = rowId
        drag.label = entry.label
        drag.origin = press.get
        drag.marker = initAnimated(index.float32 * RowHeight, damp(28))
        capture(rowId, CursorKind.Move)
      if activated(rowId):
        if drag.buttonNode == entry.nodeId:
          drag.buttonNode = ""
        else:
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
  if input.pointerReleased().isSome:
    drag.buttonNode = ""
  rows = visibleTreeRows(items, expanded)
  var dragPoint: Vec2
  var dragging = false
  var markerVisible = false
  var parentTarget: string
  if drag.active:
    let released = input.pointerReleased()
    let held = capturing(drag.source)
    let point = if released.isSome: released else: held
    drag.targetIndex = drag.fromIndex
    if point.isSome:
      dragPoint = point.get
      dragging = held.isSome and released.isNone and dragMoved(drag.origin, dragPoint)
      let bounds = widgetBounds(viewId)
      if dragMoved(drag.origin, dragPoint) and bounds.isSome and ui.over(viewId, dragPoint):
        var position = (dragPoint.y - bounds.get.y + previous) / RowHeight
        for visibleIndex in visibleRows:
          if visibleIndex < rows.len:
            let row = widgetBounds(rowKey(visibleIndex))
            if row.isSome:
              position = visibleIndex.float32 + (dragPoint.y - row.get.y) / RowHeight
              break
        let index = int(floor(position))
        let fraction = position - index.float32
        if acceptDrop != nil and index in 0 ..< rows.len and fraction in 0.25'f32 .. 0.75'f32:
          let candidate = rows[index].nodeId
          if candidate != drag.nodeId and candidate != drag.parentId and
              acceptDrop(drag.nodeId, candidate):
            parentTarget = candidate
        let boundary = int(floor(position + 0.5'f32))
        var sibFirst = rows.len
        var sibLast = -1
        var sourcePresent = false
        for index, entry in rows:
          if entry.parentId == drag.parentId:
            sibFirst = min(sibFirst, index)
            sibLast = index
            if entry.nodeId == drag.nodeId: sourcePresent = true
        if not sourcePresent:
          parentTarget = ""
        elif parentTarget.len == 0:
          drag.insertAt = clamp(boundary, sibFirst, sibLast + 1)
          drag.targetIndex = dragDropIndex(rows, drag.parentId, drag.nodeId, drag.insertAt).toIndex
          markerVisible = dragging and drag.targetIndex != drag.fromIndex
    if held.isNone or released.isSome:
      if released.isSome:
        if parentTarget.len > 0:
          emit TreeDroppedOn(id: id, nodeId: drag.nodeId, targetId: parentTarget)
        elif drag.targetIndex != drag.fromIndex:
          emit TreeReordered(id: id, nodeId: drag.nodeId,
            fromIndex: drag.fromIndex, toIndex: drag.targetIndex)
        rows = visibleTreeRows(items, expanded)
      parentTarget = ""
      drag.active = false
  ui.drawDragPreview(key & "/drag-preview", drag.preview, drag.label,
    drag.origin, dragPoint, dragging)

  if pickedId.len > 0:
    emit TreePicked(id: id, nodeId: pickedId, label: pickedLabel)

  let shownContent = rows.len.float32 * RowHeight
  let shown = scrollWindowOffset(viewId, trackId, shownContent, page, scroll)
  let window = visibleItems(shown, page, RowHeight, rows.len)
  var knownRows: HashSet[string]
  for entry in rows:
    knownRows.incl entry.nodeId
  var entrances: Table[string, Animated[float32]]
  for index in window:
    let nodeId = rows[index].nodeId
    if nodeId in drag.entrances:
      entrances[nodeId] = drag.entrances[nodeId]
    elif drag.seenRows and nodeId notin drag.previousRows:
      entrances[nodeId] = initAnimated(0'f32, tween(0.16'f32))
  drag.seenRows = true
  drag.previousRows = move knownRows
  drag.entrances = move entrances

  let body = scrollWindow(viewId, width, page, vec2(0, window.a.float32 * RowHeight - shown)):
    var nodes: seq[WidgetNode]
    for index in window:
      let entry = rows[index]
      let rowId = rowKey(index)
      let isSelected = selected == entry.nodeId
      let isDropTarget = dropTarget == entry.nodeId or parentTarget == entry.nodeId
      let turn = if entry.hasChildren:
                   animate(childId(key, "motion/twisty/" & entry.nodeId),
                     if entry.expanded: 1'f32 else: 0'f32,
                     tween(0.16'f32), parent = rowId)
                 else: 0'f32
      var entrance = 1'f32
      if entry.nodeId in drag.entrances:
        entrance = animStep(drag.entrances[entry.nodeId], 1'f32)
        if entrance == 1'f32: drag.entrances.del(entry.nodeId)
      let opacity = lerp(0.25'f32, 1'f32, entrance)
      let twistyX = 4'f32 + entry.depth.float32 * indentStep - 4 * (1 - entrance)
      let textX = twistyX + 16'f32
      let isDragged = dragging and entry.nodeId == drag.nodeId
      let node = region(childId(rowId.widgetIdLabel, "face"), onChange(),
                        (width, RowHeight, entry.label, entry.hasChildren,
                         isSelected, isDropTarget, isDragged, opacity, twistyX, textX, turn,
                         entry.accent.r, entry.accent.g, entry.accent.b,
                         entry.accent.a)):
        let theme = theme
        let shade = if isDropTarget: lerp(theme.panel, theme.accent, 0.36'f32)
                    elif isSelected: lerp(theme.panel, theme.accent, 0.18'f32)
                    elif visualState(rowId) == WidgetState.Depressed: lerp(theme.panel, theme.accent, 0.3'f32)
                    elif hovered(rowId): theme.border
                    else: theme.panel
        let ink = if entry.accent.a > 0: entry.accent
                  elif isSelected: theme.accent
                  else: theme.text
        let bg = animColor(childId(key, "motion/fill/" & entry.nodeId), shade, parent = rowId)
        let edge = animColor(childId(key, "motion/edge/" & entry.nodeId),
          if isFocused(rowId) or isDropTarget or isDragged: theme.accent
          else: withAlpha(theme.accent, 0), parent = rowId)
        ui.build:
          box(rowId, id = rowId, width = px(width), height = px(RowHeight),
              shrink = 0):
            fill(bg)
            if edge.a > 0.004'f32:
              outline(edge)
            if entry.hasChildren:
              PaintTriangle(corners: treeTwisty(turn),
                triangleColor: withAlpha(
                  if entry.accent.a > 0: entry.accent else: theme.muted,
                  opacity),
                area: DrawArea(y: 0.5, width: 0, height: 0,
                  offsetX: twistyX + 3'f32, offsetY: -3'f32,
                  offsetWidth: 7'f32, offsetHeight: 6'f32))
            textPaint(entry.label, ControlTextSize, withAlpha(ink, opacity),
              insetArea(textX, 0, 8, 0))
            if entry.button.len > 0:
              let bx = width - TreeButtonMargin - TreeButtonWidth
              let by = (RowHeight - TreeButtonHeight) / 2
              PaintRect(fill: theme.field,
                area: localArea(rect(bx, by, TreeButtonWidth, TreeButtonHeight)))
              let buttonInkW = ui.font.textWidth(entry.button, ControlTextSize)
              textPaint(entry.button, ControlTextSize, ink,
                insetArea(bx + (TreeButtonWidth - buttonInkW) / 2, 0,
                          TreeButtonMargin, 0))
      nodes.add node
    if markerVisible:
      let markerY = ui.animStep(drag.marker, drag.insertAt.float32 * RowHeight) - shown
      ui.gui.paint(viewId, PaintRect(fill: ui.theme.accent,
        area: localArea(rect(0, markerY - 1, width, 2))))
    if rows.len == 0:
      nodes.add Label("No nodes to display.", muted = true)
    column(nodes, gap = 0'px, align = AlignStart)
  let track = scrollBarNode(trackId, shownContent, page, scroll, tip = tooltips)
  row([body, track], gap = px(ScrollbarGap), align = AlignStart, overflowY = OverflowMode.Clip)
