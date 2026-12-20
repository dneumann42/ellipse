## Widget tree pane: the active root widget's call tree, built on
## the same Tree widget as the widget finder. Expanding a node
## reveals its children in the tree; clicking a row expands it and
## the selected node's props form (the shared PropsForm) sits
## directly below the tree. Clicking or keyboard-picking a row selects the
## call (routed through the editor app like other selections).

import std/[sets, strutils]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ../model/[types, lookup, catalog]
import ./inspectorPane

proc treePathKey*(path: seq[int]): string =
  ## stable string key for a call path, used as the Tree node id
  result = ""
  for i, step in path:
    if i > 0: result.add '/'
    result.add $step

proc parseTreePathKey*(key: string): seq[int] =
  ## inverse of treePathKey; empty for anything malformed
  if key.len == 0:
    return
  for part in key.split('/'):
    if part.len == 0:
      return @[]
    for c in part:
      if c notin '0' .. '9':
        return @[]
    try:
      result.add parseInt(part)
    except ValueError:
      return @[]

proc elemLabel(elem: UiElem): string =
  if elem.kind == ueCall:
    elem.callName
  else:
    let text = nifToNim(elem.nif).strip()
    let line = if text.len > 0: text.splitLines()[0] else: ""
    if line.len <= 40: line else: line[0 ..< 40] & "\u2026"

proc treeItems*(elems: seq[UiElem]; parent: seq[int]): seq[TreeNode] =
  ## the active root's call tree as Tree items, ids are path keys
  for i, elem in elems:
    let path = parent & i
    let id = treePathKey(path)
    if elem.kind == ueCall and elem.children.len > 0:
      result.add treeNode(elemLabel(elem), treeItems(elem.children, path), id)
    else:
      result.add treeLeaf(elemLabel(elem), id)

proc addExpanded(set: var seq[string]; key: string) =
  if key notin set:
    set.add key

func hitsDropTarget*(ui: WidgetUi; id: WidgetId; point: Vec2): bool =
  let bounds = ui.gui.widgetBounds(id)
  bounds.isSome and bounds.get.contains(point) and
    ui.gui.runtime.layout.surfaceOf(id) == ui.externalOverlays.inputSurface and
    not ui.gui.occluded(id, point)

proc treeRowPathAt*(m: EditorModel; widgetUi: WidgetUi;
                    point: Vec2): seq[int] =
  ## Resolve against the last drawn layout, including its viewport clip.
  for fc in m.flatCalls:
    if widgetUi.hitsDropTarget(childId("uisnap/tree", treePathKey(fc.path)), point):
      return fc.path
  @[]

proc treeNodeDraggable(nodeId: string): bool =
  ## every call row can be dragged to reorder among its siblings
  nodeId.len > 0

widget TreePaneBody(m: var EditorModel, st: var EditorUiState,
                    available: Rect) -> WidgetNode {.Region.}:
  emits WidgetTreeSelectRequested(path: seq[int])
  emits WidgetTreeReorderRequested(parentPath: seq[int], fromIndex: int,
    toIndex: int)
  emits WidgetTreeMoveRequested(source: seq[int], target: seq[int])
  watches m.selectedTop, m.selectedPath, m.version, st.dragSeq
  let (okw, w) = selectedWidget(m)
  if not okw or w.body.len == 0:
    return Label("No widget selected", size = 13, muted = true,
      height = 20)
  let items = treeItems(w.body, @[])
  let sel = m.selectedPath.value
  let selKey = treePathKey(sel)
  let allIds = treeNodeIds(items)
  st.widgetTreeSelected = if selKey in allIds: selKey else: ""
  ## reveal the selection: ancestors of the selected call open up
  for i in 1 ..< sel.len:
    addExpanded(st.widgetTreeExpanded, treePathKey(sel[0 ..< i]))
  ## the props form below the tree is sized for up front: the tree
  ## page gets whatever height remains (finder-style virtualisation)
  let propsForSel = sel.len > 0 and selKey in allIds
  var propsEst = 0'f32
  if propsForSel:
    propsEst = 36'f32
    for row in st.propRows:
      propsEst += 33'f32
      if row.kind == pkPadding:
        propsEst += 100'f32
  let visibleRows = clamp(int((available.h - propsEst) / treeRowHeight),
    6, 1000)
  let dragPoint = vec2(st.drag.x, st.drag.y)
  let dropTarget = if st.drag.active and dragMoved(vec2(st.drag.fromX, st.drag.fromY), dragPoint):
                     treePathKey(treeRowPathAt(m, currentUi(), dragPoint))
                   else: ""
  var callIds, containers: HashSet[string]
  for call in m.flatCalls:
    let nodeId = treePathKey(call.path)
    callIds.incl nodeId
    if isContainerName(m, call.name): containers.incl nodeId
  let protectsBase = w.name == "RootView"
  proc canDrop(source, target: string): bool =
    source in callIds and target in containers and
      (not protectsBase or source != "0") and not target.startsWith(source & "/")
  var moveSource, moveTarget: seq[int]
  var pending: seq[int]
  var pendingHit = false
  var reorderParent: seq[int]
  var reorderFrom, reorderTo: int
  var reorderHit = false
  let treeNode = handleEvents:
    event TreeRowPressed(e):
      let p = parseTreePathKey(e.nodeId)
      if p.len > 0:
        pending = p
        pendingHit = true
    event TreePicked(e):
      let p = parseTreePathKey(e.nodeId)
      if p.len > 0:
        pending = p
        pendingHit = true
    event TreeReordered(e):
      let p = parseTreePathKey(e.nodeId)
      if p.len > 0:
        reorderParent = p[0 ..< p.len - 1]
        reorderFrom = e.fromIndex
        reorderTo = e.toIndex
        reorderHit = true
    event TreeDroppedOn(e):
      moveSource = parseTreePathKey(e.nodeId)
      moveTarget = parseTreePathKey(e.targetId)
    Tree(widgetId("uisnap/tree"), "uisnap/tree", items,
      st.widgetTreeExpanded, st.widgetTreeSelected, st.widgetTreeScroll,
      treeNodeDraggable, st.widgetTreeDrag, visibleRows = visibleRows,
      width = max(0, available.w - treeScrollbarSpace),
      stableRowIds = true, dropTarget = dropTarget, acceptDrop = canDrop)
  if pendingHit:
    ## a pick also opens the node itself, so its props form follows
    for i in 1 .. pending.len:
      addExpanded(st.widgetTreeExpanded, treePathKey(pending[0 ..< i]))
    emit WidgetTreeSelectRequested(path: pending)
  if reorderHit:
    emit WidgetTreeReorderRequested(parentPath: reorderParent,
      fromIndex: reorderFrom, toIndex: reorderTo)
  if moveSource.len > 0 and moveTarget.len > 0:
    emit WidgetTreeMoveRequested(source: moveSource, target: moveTarget)
  ## outer scroll reaches prop rows the est-sized tree page pushed
  ## past the pane bottom (largest widgets); the tree keeps its own
  ## wheel handling over its rect
  Column(gap = 6'px, overflowY = OvAuto, grow = 1,
    limits = SizeLimits(min: px(0))):
    insert treeNode
    if propsForSel:
      var selName = ""
      for fc in m.flatCalls:
        if fc.path == sel:
          selName = fc.name
          break
      Column(gap = 4'px):
        Label(if selName.len > 0: selName & " props" else: "Props",
          size = 13, muted = true, height = 20)
        PropsForm(st, "uisnap/treeprop")

widget WidgetTree(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  ## no emits here: TreePaneBody declares WidgetTreeSelectRequested
  ## and it bubbles through to the editor app handler
  watches m.selectedTop, m.selectedPath, m.version
  let list = SceneCanvas(currentUi(), "uisnap/tree-list", backdrop = false,
      limits = SizeLimits(min: px(0)), body = TreePaneBody(m, st, viewport()))
  Column(padding = 4'px, grow = 1, limits = SizeLimits(min: px(0))):
    insert list
