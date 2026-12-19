## inspector pane: header + tabs (props/events/children/source).
## Leaf row widgets handle their own Apply buttons and emit
## *Requested events that bubble to the EditorApp controller.

import std/[hashes, sequtils, strutils]
import ellipse/ui/widgets
import ../model/types
import ../model/selection
import ../model/properties

widget PropRowWidget(st: var EditorUiState, index: int) -> WidgetNode {.Focusable, Region.}:
  ## Focusable id (call site, by prop name) keys this region by name,
  ## not sibling index - stale regions can't own prop/<name> twice
  emits PropApplyRequested(name: string, text: string)
  let rowName = st.propRows[index].name
  let kind = st.propRows[index].kind
  if st.propRows[index].isVar or kind == pkSource:
    let value = st.propRows[index].curText
    return row([Label(rowName, size = 13, height = 24),
      Label(if value.len > 0: value else: "See Source", size = 13, height = 24,
        muted = true).withSizing(grow = 1, shrink = 1, limits = SizeLimits(min: px(0)))],
      gap = 6'px)
  var fired = false
  var field: WidgetNode
  if kind == pkBool:
    field = st.propRows[index].onVal.bound(v):
      Switch(widgetId("uisnap/propbool/" & rowName), rowName, v)
  else:
    let hint = case kind
      of pkInt: "Whole number"
      of pkFloat, pkFloat32: "Number"
      of pkLength: "Pixels"
      else: "Text"
    field = st.propRows[index].value.bound(v):
      TextField(widgetId("uisnap/prop/" & rowName), v, hint, width = 170)
  let text = if kind == pkBool: $st.propRows[index].onVal.value
             else: st.propRows[index].value.value
  let valid = propertyValue(kind, text).tag != "empty"
  let applyBtn = Button(widgetId("uisnap/propapply/" & rowName), "Apply",
    enabled = valid):
    event Pressed:
      fired = true
  if fired and valid:
    emit PropApplyRequested(name: rowName, text: text)
  row([Label(rowName, size = 13, height = 24),
       field.withSizing(grow = 1, shrink = 1,
         limits = SizeLimits(min: px(0))),
       applyBtn], gap = 6'px)

widget EventRowWidget(st: var EditorUiState, index: int) -> WidgetNode {.Focusable, Region.}:
  ## Focusable id (call site, by event name): see PropRowWidget
  emits EventApplyRequested(name: string, text: string)
  let evName = st.eventRows[index].name
  var fired = false
  let applyBtn = Button(widgetId("uisnap/evapply/" & evName), "Apply " & evName):
    event Pressed:
      fired = true
  let bodyF = st.eventRows[index].body.bound(v):
    MultilineField(widgetId("uisnap/ev/" & evName), v,
      "handler nim", width = 200, rows = 3, maxLines = 8)
  if fired:
    emit EventApplyRequested(name: evName,
      text: st.eventRows[index].body.value)
  column([
    Label("event " & evName, size = 13, height = 20),
    row([bodyF.withSizing(grow = 1, shrink = 1,
      limits = SizeLimits(min: px(0)))], gap = 0'px),
    applyBtn], gap = 4'px)

widget ChildrenTab(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  emits ChildSelectRequested(path: seq[int])
  emits ChildMoveRequested(path: seq[int], dir: int)
  emits ChildDeleteRequested(path: seq[int])
  var nodes: seq[WidgetNode]
  let kids = childRows(m)
  if kids.len == 0:
    nodes.add Label("No children. Drop widgets onto this container.",
      size = 13, muted = true, height = 20)
  for kid in kids:
    let kidPath = kid.path
    var doSel, doUp, doDown, doDel: bool
    let selBtn = Button(widgetId("uisnap/kid/" & $kidPath.hash), kid.name):
      event Pressed:
        doSel = true
    let upBtn = Button(widgetId("uisnap/kidup/" & $kidPath.hash), "Up"):
      event Pressed:
        doUp = true
    let downBtn = Button(widgetId("uisnap/kiddn/" & $kidPath.hash), "Down"):
      event Pressed:
        doDown = true
    let delBtn = Button(widgetId("uisnap/kiddel/" & $kidPath.hash), "X"):
      event Pressed:
        doDel = true
    if doSel:
      emit ChildSelectRequested(path: kidPath)
    if doUp:
      emit ChildMoveRequested(path: kidPath, dir: -1)
    if doDown:
      emit ChildMoveRequested(path: kidPath, dir: 1)
    if doDel:
      emit ChildDeleteRequested(path: kidPath)
    nodes.add row([selBtn.withSizing(grow = 1, shrink = 1,
        limits = SizeLimits(min: px(0))),
      upBtn, downBtn, delBtn], gap = 4'px)
  column(nodes, gap = 4'px)

widget SourceTab(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  emits CallSourceApplyRequested()
  emits DefSourceApplyRequested()
  var nodes: seq[WidgetNode]
  var doCall, doDef: bool
  let callBtn = Button(widgetId("uisnap/applycall"), "Apply call source"):
    event Pressed:
      doCall = true
  let callF = st.callSource.bound(v):
    MultilineField(widgetId("uisnap/callsrc"), v, "widget call nim",
      width = 200, rows = 5, maxLines = 12)
  nodes.add Label("Call source", size = 13, height = 20)
  nodes.add row([callF.withSizing(grow = 1, shrink = 1,
    limits = SizeLimits(min: px(0)))], gap = 0'px)
  nodes.add callBtn
  if doCall:
    emit CallSourceApplyRequested()
  nodes.add Label("Definition: " & st.defName, size = 13, height = 20)
  nodes.add Label(st.defOrigin, size = 12, muted = true, height = 18)
  if st.defEditable:
    let defBtn = Button(widgetId("uisnap/applydef"), "Apply definition"):
      event Pressed:
        doDef = true
    let defF = st.defSource.bound(v):
      MultilineField(widgetId("uisnap/defsrc"), v, "widget definition nim",
        width = 200, rows = 8, maxLines = 20)
    nodes.add row([defF.withSizing(grow = 1, shrink = 1,
      limits = SizeLimits(min: px(0)))], gap = 0'px)
    nodes.add defBtn
    if doDef:
      emit DefSourceApplyRequested()
  else:
    let (hasEnt, ent) = findWidget(st.defName)
    if hasEnt:
      nodes.add Label("module: " & ent.module, size = 12, muted = true, height = 18)
      nodes.add Label("category: " & ent.category, size = 12, muted = true, height = 18)
      nodes.add Label("features: " & ent.features.join(", "),
        size = 12, muted = true, height = 18)
      nodes.add Label("params: " & ent.params.mapIt(it.name).join(", "),
        size = 12, muted = true, height = 18)
      nodes.add Label("events: " & ent.events.join(", "),
        size = 12, muted = true, height = 18)
    nodes.add Label("Standard library definitions are read-only. " &
      "You can still edit every call site in your project.",
      size = 12, muted = true, height = 32)
  column(nodes, gap = 4'px)

widget InspectorHeader(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  ## pinned above the scroll area: name, origin, breadcrumb, tabs
  watches m.selectedTop, m.selectedCall, m.selectedPath, st.inspTab
  let ci = m.selectedCall.value
  if m.selectedTop.value < 0 or ci < 0 or ci >= m.flatCalls.len:
    return WidgetNode()
  let fc = m.flatCalls[ci]
  let (foundEntry, entry) = findWidget(fc.name)
  let origin = if fc.name in m.projectWidgets: "project widget"
    elif foundEntry: "stdlib - " & entry.module
    else: "local definition"
  var nodes: seq[WidgetNode]
  nodes.add Label(fc.name, size = 18, height = 24)
  nodes.add Label(origin, size = 12, muted = true, height = 18)
  let crumbs = breadcrumb(m)
  if crumbs.len > 0:
    nodes.add Label(crumbs, size = 12, muted = true, height = 18)
  let tabs = st.inspTab.bound(v):
    TabStrip("uisnap/insp", ["Props", "Events", "Children", "Source"], v)
  nodes.add tabs
  column(nodes, gap = 5'px)

widget InspectorBody(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  ## the scroll area: root is the OvAuto column (filling scroller)
  watches m.selectedTop, m.selectedCall, m.selectedPath, m.version, st.inspTab
  var nodes: seq[WidgetNode]
  let ci = m.selectedCall.value
  if m.selectedTop.value < 0 or ci < 0 or ci >= m.flatCalls.len:
    nodes.add Label("Select a widget (canvas click, or insert one).",
      size = 14, muted = true, height = 22)
    return column(nodes, gap = 6'px,
      overflowY = OvAuto).withSizing(grow = 1, limits = SizeLimits(min: px(0)))
  case st.inspTab.value
  of 0:
    if st.propRows.len == 0:
      nodes.add Label("No editable props.", size = 13, muted = true, height = 20)
    for i in 0 ..< st.propRows.len:
      nodes.add PropRowWidget(widgetId("uisnap/proprow/" &
        st.propRows[i].name), st, i)
  of 1:
    if st.eventRows.len == 0:
      nodes.add Label("No events.", size = 13, muted = true, height = 20)
    for i in 0 ..< st.eventRows.len:
      nodes.add EventRowWidget(widgetId("uisnap/evrow/" &
        st.eventRows[i].name), st, i)
  of 2:
    nodes.add ChildrenTab(m, st)
  else:
    nodes.add SourceTab(m, st)
  column(nodes, gap = 5'px,
    overflowY = OvAuto).withSizing(grow = 1, limits = SizeLimits(min: px(0)))

widget Inspector(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  column([InspectorHeader(m, st), InspectorBody(m, st)],
    gap = 5'px, padding = 8'px).withSizing(
      grow = 1, limits = SizeLimits(min: px(0)))
