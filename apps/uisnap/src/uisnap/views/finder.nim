## The finder keeps one project root selected and uses library rows as
## drag targets: clicking a row only selects it, insertion happens
## exclusively on drop over the canvas.

import std/strutils
import ellipse/ui/widgets
import ../model/[types, catalog]
import ../controller/runtime
import ./widgetTree

const
  finderKey = "uisnap/finder-tree"
  projectNode = "root"
  componentsNode = "category/Project components"
  palettePrefix = "pal/"

widget FinderFilters(st: var EditorUiState) -> WidgetNode {.Region.}:
  watches st.gallerySearch
  let search = st.gallerySearch.bound(v):
    TextField(widgetId("uisnap/gsearch"), v, "Search library widgets", width = 200)
  Row(gap = 0'px):
    insert search.withSizing(grow = 1, shrink = 1,
      limits = SizeLimits(min: px(0)))

widget FinderList(m: var EditorModel, st: var EditorUiState,
                  available: Rect) -> WidgetNode {.Region.}:
  emits RootSelectRequested(name: string)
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
      components.add treeLeaf(name, id = palettePrefix & name,
        tip = "Drag onto the canvas to insert")
  if components.len > 0:
    items.add treeNode("Project components", components, id = componentsNode)
  for group in finderGroups(m, query):
    var widgets: seq[TreeNode]
    for item in group.items:
      widgets.add treeLeaf(item.name & item.badge, id = palettePrefix & item.name,
        tip = "Drag onto the canvas to insert")
    items.add treeNode(group.heading, widgets, id = "category/" & group.heading)
  if not st.finderBuilt:
    st.finderBuilt = true
    for branch in expandedTreeNodes(items):
      if branch != componentsNode:
        st.finderExpanded.add branch
  if st.finderQuery != query:
    st.finderQuery = query
    st.finderScroll = ScrollPosition()
    st.finderSearchExpanded = expandedTreeNodes(items)

  var picker, source: WidgetNode
  let pickerHeight = if m.projectWidgets.len > 0: controlHeight + 4 else: 0'f32
  if m.projectWidgets.len > 0:
    st.finderRootChoice = m.projectWidgets.find(rootName)
    var pickedRoot = -1
    picker = handleEvents:
      event Picked(e):
        pickedRoot = e.index
      ComboBox(widgetId("uisnap/project-root"), "uisnap/project-root",
        m.projectWidgets, st.finderRootChoice, "Project root",
        width = available.w).withSizing(grow = 1, limits = SizeLimits(min: px(0)))
    source = Button(widgetId("uisnap/edit-root"), "Source",
        enabled = rootName.len > 0):
      event Pressed:
        emit FinderEditRequested(name: rootName)
    if pickedRoot >= 0:
      emit RootSelectRequested(name: m.projectWidgets[pickedRoot])

  st.finderSelected = if rootName.len > 0: projectNode else: ""
  var pressedName: string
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
    Tree(widgetId(finderKey), finderKey, items,
      expanded[],
      st.finderSelected, st.finderScroll, nil, st.finderTreeDrag,
      visibleRows = max(1, int((available.h - pickerHeight) / treeRowHeight)),
      width = max(0, available.w - treeScrollbarSpace), stableRowIds = true,
      fixedSelection = true)

  if rootActivated:
    emit RootSelectRequested(name: rootName)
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
      ## wake the tree pane so its drop-target outline tracks along
      st.dragSeq := st.dragSeq.value + 1
    else:
      let dropped = input.pointer
      let moved = abs(dropped.x - st.drag.fromX) + abs(dropped.y - st.drag.fromY)
      let bounds = widgetBounds(widgetId(canvasKey))
      if moved >= 6:
        if (bounds.isSome and bounds.get.contains(dropped)) or
            treeRowPathAt(m, currentUi(), dropped).len > 0:
          emit FinderDropped(name: st.drag.name, x: dropped.x, y: dropped.y)
        else:
          emit FinderDropCancelled(name: st.drag.name)
      st.drag = DragState()
      st.dragJustEnded = true
  Column(gap = 4'px, grow = 1, limits = SizeLimits(min: px(0))):
    if m.projectWidgets.len > 0:
      Row(gap = 4'px):
        insert picker
        insert source
    insert hierarchy

widget WidgetFinder(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  let filters = FinderFilters(st)
  let list = SceneCanvas(currentUi(), "uisnap/finder-list", backdrop = false,
      limits = SizeLimits(min: px(0)), body = FinderList(m, st, viewport()))
  Column(gap = 4'px, padding = 4'px, grow = 1,
    limits = SizeLimits(min: px(0))):
    insert filters
    insert list
