## The finder keeps one project root selected and starts palette drags
## from library rows.

import std/strutils
import ellipse/ui/widgets
import ../model/[types, catalog]

const
  FinderKey = "uisnap/finder-tree"
  ProjectNode = "root"
  ComponentsNode = "category/Project components"
  PalettePrefix = "pal/"

widget FinderFilters(st: var EditorUiState) -> WidgetNode {.Region.}:
  watches st.gallerySearch
  let search = st.gallerySearch.bound(v):
    TextField(widgetId("uisnap/gsearch"), v, "Search library widgets", width = 200)
  var newHit = false
  let newIcon = IconButton(widgetId("uisnap/newwidget"), IconPlus):
    event Pressed:
      newHit = true
  let newBtn = newIcon.tip("New widget")
  if newHit:
    st.widgetFormRev := 0 ## quick-create dialog, not the full form
    st.showWidgetForm := true
  Row(gap = 4'px):
    insert search.withSizing(grow = 1, shrink = 1,
      limits = SizeLimits(min: px(0)))
    insert newBtn

widget FinderList(m: var EditorModel, st: var EditorUiState,
                  available: Rect) -> WidgetNode {.Region.}:
  emits RootSelectRequested(name: string)
  emits FinderEditRequested(name: string)
  watches st.gallerySearch, m.version, m.selectedTop, m.path
  let top = m.selectedTop.value
  let rootName = if top >= 0 and top < m.doc.tops.len: m.doc.tops[top].widgetName
                 else: ""
  let query = st.gallerySearch.value
  let searching = query.len > 0
  var items: seq[TreeNode]
  if rootName.len > 0:
    items.add treeLeaf(rootName, id = ProjectNode, tip = "Widget on the canvas")
  var components: seq[TreeNode]
  for name in m.projectWidgets:
    if name != rootName and (not searching or query.toLowerAscii() in name.toLowerAscii()):
      components.add treeLeaf(name, id = PalettePrefix & name,
        tip = "Drag onto the canvas or a tree row")
  if components.len > 0:
    items.add treeNode("Project components", components, id = ComponentsNode)
  for group in finderGroups(m, query):
    var widgets: seq[TreeNode]
    for item in group.items:
      widgets.add treeLeaf(item.name & item.badge, id = PalettePrefix & item.name,
        tip = "Drag onto the canvas or a tree row")
    items.add treeNode(group.heading, widgets, id = "category/" & group.heading)
  if st.finderQuery != query:
    st.finderQuery = query
    st.finderScroll = ScrollPosition()
    st.finderSearchExpanded = expandedTreeNodes(items)

  var picker, source: WidgetNode
  let pickerHeight = if m.projectWidgets.len > 0: ControlHeight + 4 else: 0'f32
  if m.projectWidgets.len > 0:
    st.finderRootChoice = m.projectWidgets.find(m.previewWidget.value)
    var pickedRoot = -1
    picker = handleEvents:
      event Picked(e):
        pickedRoot = e.index
      ComboBox(widgetId("uisnap/project-root"), "uisnap/project-root",
        m.projectWidgets, st.finderRootChoice, "Canvas widget",
        width = available.w).withSizing(grow = 1, limits = SizeLimits(min: px(0)))
    source = Button(widgetId("uisnap/edit-root"), "Source",
        enabled = rootName.len > 0):
      event Pressed:
        emit FinderEditRequested(name: rootName)
    if pickedRoot >= 0:
      emit RootSelectRequested(name: m.projectWidgets[pickedRoot])

  st.finderSelected = if rootName.len > 0: ProjectNode else: ""
  var pressedName: string
  var pressedId: WidgetId
  var position: Vec2
  var rootActivated = false
  let expanded = if searching: addr st.finderSearchExpanded
                 else: addr st.finderExpanded
  let hierarchy = handleEvents:
    event TreeRowPressed(e):
      if e.nodeId.startsWith(PalettePrefix):
        pressedName = e.nodeId[PalettePrefix.len .. ^1]
        pressedId = e.rowId
        position = vec2(e.x, e.y)
    event TreeActivated(e):
      if e.nodeId == ProjectNode:
        rootActivated = true
    Tree(widgetId(FinderKey), FinderKey, items,
      expanded[],
      st.finderSelected, st.finderScroll, nil, st.finderTreeDrag,
      visibleRows = max(1, int((available.h - pickerHeight) / TreeRowHeight)),
      width = max(0, available.w - TreeScrollbarSpace), stableRowIds = true,
      fixedSelection = true)

  if rootActivated:
    emit RootSelectRequested(name: rootName)
  if pressedName.len > 0 and not st.drag.active:
    capture(pressedId, CursorKind.Move)
    st.drag = DragState(active: true, name: pressedName, itemId: pressedId,
      fromX: position.x, fromY: position.y, x: position.x, y: position.y,
      wasHeld: true)
    st.dragSeq := st.dragSeq.value + 1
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
