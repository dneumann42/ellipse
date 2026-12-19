## Widget tree pane: the active root widget's call tree, built on
## the same Tree widget as the widget finder. Expanding a node
## reveals its children in the tree; clicking a row expands it and
## the selected node's props form (the shared PropsForm) sits
## directly below the tree. Clicking or keyboard-picking a row selects the
## call (routed through the editor app like other selections).

import std/strutils
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ../model/[types, lookup]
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

proc treeRowPathAt*(m: EditorModel; widgetUi: var WidgetUi;
                    point: Vec2): seq[int] =
  ## the rendered tree row under a point (drop target), [] when none;
  ## only rows in the tree's current page have bounds
  for fc in m.flatCalls:
    let b = widgetUi.gui.widgetBounds(
      widgetId("uisnap/tree/" & treePathKey(fc.path)))
    if b.isSome and b.get.contains(point):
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
  ## a drag whose release edge was missed (region did not rerun
  ## that frame) would block every later drag: clear it once the
  ## pointer is up and no release edge is pending this frame
  if st.widgetTreeDrag.active and not input.held and
      input.pointerReleased().isNone:
    st.widgetTreeDrag.active = false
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
    Tree(widgetId("uisnap/tree"), "uisnap/tree", items,
      st.widgetTreeExpanded, st.widgetTreeSelected, st.widgetTreeScroll,
      treeNodeDraggable, st.widgetTreeDrag, visibleRows = visibleRows,
      width = max(0, available.w - treeScrollbarSpace),
      stableRowIds = true)
  if pendingHit:
    ## a pick also opens the node itself, so its props form follows
    for i in 1 .. pending.len:
      addExpanded(st.widgetTreeExpanded, treePathKey(pending[0 ..< i]))
    emit WidgetTreeSelectRequested(path: pending)
  if reorderHit:
    emit WidgetTreeReorderRequested(parentPath: reorderParent,
      fromIndex: reorderFrom, toIndex: reorderTo)
  if st.drag.active:
    ## palette drag hover: outline the row a drop would land on
    let target = treeRowPathAt(m, currentUi(),
      vec2(st.drag.x, st.drag.y))
    if target.len > 0:
      currentUi().gui.paint(
        widgetId("uisnap/tree/" & treePathKey(target)),
        outline(theme.accent))
  var nodes: seq[WidgetNode] = @[treeNode]
  if propsForSel:
    var selName = ""
    for fc in m.flatCalls:
      if fc.path == sel:
        selName = fc.name
        break
    nodes.add Column([
      Label(if selName.len > 0: selName & " props" else: "Props",
        size = 13, muted = true, height = 20),
      PropsForm(st, "uisnap/treeprop")], gap = 4'px)
  ## outer scroll reaches prop rows the est-sized tree page pushed
  ## past the pane bottom (largest widgets); the tree keeps its own
  ## wheel handling over its rect
  Column(nodes, gap = 6'px, overflowY = OvAuto)
    .withSizing(grow = 1, limits = SizeLimits(min: px(0)))

widget WidgetTree(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  ## no emits here: TreePaneBody declares WidgetTreeSelectRequested
  ## and it bubbles through to the editor app handler
  watches m.selectedTop, m.selectedPath, m.version
  let list = SceneCanvas(currentUi(), "uisnap/tree-list", backdrop = false,
      limits = SizeLimits(min: px(0)), body = TreePaneBody(m, st, viewport()))
  Column([list], padding = 4'px).withSizing(grow = 1,
    limits = SizeLimits(min: px(0)))
