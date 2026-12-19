## widget finder (gallery pane): search field + scrollable grouped
## catalog. FinderItem owns click/drag tracking and emits
## FinderPicked / FinderDropped / FinderDropCancelled /
## FinderEditRequested; EditorApp routes them to the model.

import std/strutils
import ellipse/ui/widgets
import ../model/types
import ../model/catalog
import ../controller/runtime


widget FinderItem(st: var EditorUiState, itemName: string,
                  badge: string, editable: bool) -> WidgetNode {.Focusable, Region.}:
  ## Focusable injects id (pal/<name> from the call site): the
  ## explicit id keys this region by item name, not sibling index,
  ## so filtering can never leave a stale region owning pal/<name>
  emits FinderPicked(name: string)
  emits FinderDropped(name: string, x: float32, y: float32)
  emits FinderDropCancelled(name: string)
  emits FinderEditRequested(name: string)
  let canvasBounds = widgetBounds(widgetId(canvasKey))
  proc onCanvas(x, y: float32): bool =
    canvasBounds.isSome and canvasBounds.get.contains(vec2(x, y))
  let press = pressIn(id)
  if press.isSome and not pointerUsed and not st.drag.wasHeld and over(id, press.get):
    pointerUsed = true
    capture(id, ckMove)
    st.drag = DragState(active: true, name: itemName,
      origin: if editable: "project" else: "stdlib",
      itemId: id, fromX: press.get.x, fromY: press.get.y,
      x: press.get.x, y: press.get.y, wasHeld: true)
  elif st.drag.active and st.drag.itemId == id:
    let cap = capturing(id)
    if cap.isSome:
      st.drag.x = cap.get.x
      st.drag.y = cap.get.y
    else:
      let moved = abs(st.drag.x - st.drag.fromX) +
        abs(st.drag.y - st.drag.fromY)
      let dropX = st.drag.x
      let dropY = st.drag.y
      st.drag.active = false
      st.drag.wasHeld = false
      st.dragJustEnded = true
      if moved < 6.0'f32:
        emit FinderPicked(name: itemName)
      elif onCanvas(dropX, dropY):
        emit FinderDropped(name: itemName, x: dropX, y: dropY)
      else:
        emit FinderDropCancelled(name: itemName)
      st.drag.name = ""
  var doEdit = false
  var editBtn: WidgetNode
  if editable:
    editBtn = Button(widgetId("uisnap/editdef/" & itemName), "src",
      width = 48'px):
      event Pressed:
        doEdit = true
  if doEdit:
    emit FinderEditRequested(name: itemName)
  let isDrag = st.drag.active and st.drag.itemId == id
  let vst = visualState(id)
  let ink = if isDrag: theme.accent else: theme.text
  let fillInk = if isDrag: theme.accent
    elif vst == wsDepressed: shade(theme.field, 0.8'f32)
    elif vst == wsHovered: shade(theme.field, 1.25'f32)
    else: theme.field
  let cell = currentUi().gui.build:
    box(id, id = id, height = 28'px, grow = 1):
      fill(fillInk, 6)
      textPaint(itemName & badge, 14, ink)
  if editable:
    Row([cell, editBtn], gap = 4'px)
  else:
    Row([cell], gap = 0'px)

widget FinderFilters(st: var EditorUiState) -> WidgetNode {.Region.}:
  ## pinned above the scroll area: always visible while scrolling
  watches st.gallerySearch
  let searchF = st.gallerySearch.bound(v):
    TextField(widgetId("uisnap/gsearch"), v, "search widgets", width = 200)
  Row([searchF.withSizing(grow = 1, shrink = 1,
    limits = SizeLimits(min: px(0)))], gap = 0'px)

widget FinderList(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  ## the scroll area: this widget's ROOT is the OvAuto column, which
  ## is what makes the runtime treat it as a filling scroller (a
  ## nested OvAuto node inside another region root never scrolls)
  watches st.gallerySearch, m.version
  var nodes: seq[WidgetNode]
  for group in finderGroups(m, st.gallerySearch.value):
    nodes.add Label("## " & group.heading, size = 13, muted = true, height = 20)
    for item in group.items:
      nodes.add FinderItem(widgetId("uisnap/pal/" & item.name), st,
        item.name, item.badge, editable = item.origin == "project")
  Column(nodes, gap = 2'px,
    padding = Insets(left: 0'px, top: 0'px, right: 0'px, bottom: 6'px),
    overflowY = OvAuto).withSizing(grow = 1, limits = SizeLimits(min: px(0)))

widget WidgetFinder(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  ## column layout: filters on top, scroll area growing to fill the
  ## rest of the dock panel
  Column([FinderFilters(st), FinderList(m, st)], gap = 4'px,
    padding = 6'px).withSizing(grow = 1, limits = SizeLimits(min: px(0)))
