## The finder keeps one project root selected and uses library rows as
## insertion and drag targets.

import std/strutils
import ellipse/ui/widgets
import ../model/[types, catalog]
import ../controller/runtime

const
  finderKey = "uisnap/finder-tree"
  projectNode = "root"
  componentsNode = "category/Project components"
  palettePrefix = "pal/"

widget FinderFilters(st: var EditorUiState) -> WidgetNode {.Region.}:
  watches st.gallerySearch
  let search = st.gallerySearch.bound(v):
    TextField(widgetId("uisnap/gsearch"), v, "Search library widgets", width = 200)
  Row([search.withSizing(grow = 1, shrink = 1,
    limits = SizeLimits(min: px(0)))], gap = 0'px)

widget FinderList(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  emits RootSelectRequested(name: string)
  emits FinderPicked(name: string)
  emits FinderDropped(name: string, x: float32, y: float32)
  emits FinderDropCancelled(name: string)
  emits FinderEditRequested(name: string)
  watches st.gallerySearch, m.version, m.selectedTop, m.path
  let top = m.selectedTop.value
  let rootName = if top >= 0 and top < m.doc.tops.len: m.doc.tops[top].widgetName
                 else: ""
  let query = st.gallerySearch.value
  let searching = query.len > 0
  var items: seq[TreeNode]
  if rootName.len > 0:
    items.add treeLeaf(rootName, id = projectNode, tip = "Active project root")
  var components: seq[TreeNode]
  for name in m.projectWidgets:
    if name != rootName and (not searching or query.toLowerAscii() in name.toLowerAscii()):
      components.add treeLeaf(name, id = palettePrefix & name)
  if components.len > 0:
    items.add treeNode("Project components", components, id = componentsNode)
  for group in finderGroups(m, query):
    var widgets: seq[TreeNode]
    for item in group.items:
      widgets.add treeLeaf(item.name & item.badge, id = palettePrefix & item.name)
    items.add treeNode(group.heading, widgets, id = "category/" & group.heading)
  if not st.finderBuilt:
    st.finderBuilt = true
    for branch in expandedTreeNodes(items):
      if branch != componentsNode:
        st.finderExpanded.add branch
  if st.finderQuery != query:
    st.finderQuery = query
    st.finderScroll.offset = 0
    st.finderSearchExpanded = expandedTreeNodes(items)

  var nodes: seq[WidgetNode]
  let view = viewport()
  let header = widgetBounds(widgetId("uisnap-dock/pane/gallery"))
  let footer = widgetBounds(widgetId("uisnap-dock/foot/gallery"))
  let paneWidth = if footer.isSome: footer.get.w else: min(268'f32, view.w)
  let topY = if header.isSome: header.get.y else: view.y + 50
  let viewEnd = view.y + view.h
  let bottomSplit = widgetBounds(widgetId("uisnap-dock/split/bottom"))
  let dockEnd = if bottomSplit.isSome: bottomSplit.get.y else: viewEnd - 178
  let paneEnd = if footer.isSome: footer.get.y else: viewEnd
  let paneHeight = min(paneEnd, if topY < dockEnd: dockEnd else: viewEnd) - topY
  let pickerHeight = if m.projectWidgets.len > 0: 40 else: 0
  if m.projectWidgets.len > 0:
    st.finderRootChoice = m.projectWidgets.find(rootName)
    var pickedRoot = -1
    let picker = handleEvents:
      event Picked(e):
        pickedRoot = e.index
      ComboBox(widgetId("uisnap/project-root"), "uisnap/project-root",
        m.projectWidgets, st.finderRootChoice, "Project root",
        width = max(78, paneWidth - 100))
    let source = Button(widgetId("uisnap/edit-root"), "Source",
        enabled = rootName.len > 0):
      event Pressed:
        emit FinderEditRequested(name: rootName)
    if pickedRoot >= 0:
      emit RootSelectRequested(name: m.projectWidgets[pickedRoot])
    nodes.add Row([picker, source], gap = 4'px)

  st.finderSelected = if rootName.len > 0: projectNode else: ""
  var pressedName, activatedName: string
  var pressedId: WidgetId
  var position: Vec2
  var rootActivated = false
  let expanded = if searching: addr st.finderSearchExpanded
                 else: addr st.finderExpanded
  let hierarchy = handleEvents:
    event TreeRowPressed(e):
      if e.nodeId.startsWith(palettePrefix):
        pressedName = e.nodeId[palettePrefix.len .. ^1]
        pressedId = e.rowId
        position = vec2(e.x, e.y)
    event TreeActivated(e):
      if e.nodeId == projectNode:
        rootActivated = true
      elif not e.byPointer and e.nodeId.startsWith(palettePrefix):
        activatedName = e.nodeId[palettePrefix.len .. ^1]
    Tree(widgetId(finderKey), finderKey, items,
      expanded[],
      st.finderSelected, st.finderScroll, nil, st.finderTreeDrag,
      visibleRows = max(2, int((paneHeight - 76 - pickerHeight.float32) / treeRowHeight)),
      width = max(72, paneWidth - 25), stableRowIds = true, fixedSelection = true)
  nodes.add hierarchy

  if rootActivated:
    emit RootSelectRequested(name: rootName)
  if activatedName.len > 0:
    emit FinderPicked(name: activatedName)
  if pressedName.len > 0 and not st.drag.active:
    capture(pressedId, ckMove)
    st.drag = DragState(active: true, name: pressedName, itemId: pressedId,
      fromX: position.x, fromY: position.y, x: position.x, y: position.y,
      wasHeld: true)
  if st.drag.active:
    let held = capturing(st.drag.itemId)
    if held.isSome:
      st.drag.x = held.get.x
      st.drag.y = held.get.y
    else:
      let dropped = input.pointer
      let moved = abs(dropped.x - st.drag.fromX) + abs(dropped.y - st.drag.fromY)
      let bounds = widgetBounds(widgetId(canvasKey))
      if moved < 6:
        emit FinderPicked(name: st.drag.name)
      elif bounds.isSome and bounds.get.contains(dropped):
        emit FinderDropped(name: st.drag.name, x: dropped.x, y: dropped.y)
      else:
        emit FinderDropCancelled(name: st.drag.name)
      st.drag = DragState()
      st.dragJustEnded = true
  Column(nodes, gap = 4'px).withSizing(grow = 1, limits = SizeLimits(min: px(0)))

widget WidgetFinder(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  Column([FinderFilters(st), FinderList(m, st)], gap = 4'px,
    padding = 6'px).withSizing(grow = 1, limits = SizeLimits(min: px(0)))
