## Inspector tabs for properties, events, children and source.

import std/[hashes, sequtils, strutils]
import ellipse/ui/widgets
import ./[lengthField, enumField, paddingField]
import ../model/[types, properties]
import ../model/selection
import ../controller/inspectorEdits

widget PropRowWidget(st: var EditorUiState, index: int,
                         base: string) -> WidgetNode {.Focusable, Region.}:
  ## Focusable id (call site, by prop name) keys this region by name,
  ## not sibling index - stale regions can't own prop/<name> twice
  let rowName = st.propRows[index].name
  let kind = st.propRows[index].kind
  if st.propRows[index].isVar or kind == pkSource:
    let value = st.propRows[index].curText
    return Row([Label(rowName, size = 13, height = 24),
      Label(if value.len > 0: value else: "See Source", size = 13, height = 24,
        muted = true).withSizing(grow = 1, shrink = 1, limits = SizeLimits(min: px(0)))],
      gap = 6'px)
  var field: WidgetNode
  if kind == pkBool:
    field = st.debouncedField(st.propRows[index].onVal, (ifProp, rowName), v):
      Switch(widgetId(base & "bool/" & rowName), rowName, v)
  elif kind == pkLength:
    field = st.debouncedField(st.propRows[index].value, (ifProp, rowName), v):
      LengthField(widgetId(base & "/" & rowName), v, width = 170)
  elif kind == pkJustify:
    field = st.debouncedField(st.propRows[index].value, (ifProp, rowName), v):
      EnumField(widgetId(base & "/" & rowName), v,
        justifyLabels, justifyNames)
  elif kind == pkAlign:
    field = st.debouncedField(st.propRows[index].value, (ifProp, rowName), v):
      EnumField(widgetId(base & "/" & rowName), v,
        alignLabels, alignNames)
  elif kind == pkOverflow:
    field = st.debouncedField(st.propRows[index].value, (ifProp, rowName), v):
      EnumField(widgetId(base & "/" & rowName), v,
        overflowLabels, overflowNames)
  elif kind == pkPadding:
    field = st.debouncedField(st.propRows[index].value, (ifProp, rowName), v):
      PaddingField(widgetId(base & "/" & rowName), v)
  else:
    let hint = case kind
      of pkInt: "Whole number"
      of pkFloat, pkFloat32: "Number"
      else: "Text"
    field = st.debouncedField(st.propRows[index].value, (ifProp, rowName), v):
      TextField(widgetId(base & "/" & rowName), v, hint, width = 170)
  Row([Label(rowName, size = 13, height = 24),
       field.withSizing(grow = 1, shrink = 1,
         limits = SizeLimits(min: px(0)))], gap = 6'px)

widget EventRowWidget(st: var EditorUiState, index: int) -> WidgetNode {.Focusable, Region.}:
  let evName = st.eventRows[index].name
  let bodyF = st.debouncedField(st.eventRows[index].body, (ifEvent, evName), v):
    MultilineField(widgetId("uisnap/ev/" & evName), v,
      "handler nim", width = 200, rows = 3, maxLines = 8)
  Column([
    Label("event " & evName, size = 13, height = 20),
    Row([bodyF.withSizing(grow = 1, shrink = 1,
      limits = SizeLimits(min: px(0)))], gap = 0'px)], gap = 4'px)

widget ChildrenTab(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  emits ChildSelectRequested(path: seq[int])
  emits ChildMoveRequested(path: seq[int], dir: int)
  emits ChildDeleteRequested(path: seq[int])
  var nodes: seq[WidgetNode]
  let path = m.selectedPath.value
  if path.len > 1:
    var parentPicked = false
    let parent = Button(widgetId("uisnap/inspect-parent"), "Select parent"):
      event Pressed:
        parentPicked = true
    if parentPicked:
      emit ChildSelectRequested(path: path[0 .. ^2])
    nodes.add parent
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
    nodes.add Row([selBtn.withSizing(grow = 1, shrink = 1,
        limits = SizeLimits(min: px(0))),
      upBtn, downBtn, delBtn], gap = 4'px)
  Column(nodes, gap = 4'px)

widget SourceTab(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  var nodes: seq[WidgetNode]
  if m.selectedCall.value >= 0:
    let callF = st.debouncedField(st.callSource, (ifCall, ""), v):
      MultilineField(widgetId("uisnap/callsrc"), v, "widget call nim",
        width = 200, rows = 5, maxLines = 12)
    nodes.add Label("Call source", size = 13, height = 20)
    nodes.add Row([callF.withSizing(grow = 1, shrink = 1,
      limits = SizeLimits(min: px(0)))], gap = 0'px)
  nodes.add Label("Definition: " & st.defName, size = 13, height = 20)
  nodes.add Label(st.defOrigin, size = 12, muted = true, height = 18)
  if st.defEditable:
    let defF = st.debouncedField(st.defSource, (ifDefinition, st.defName), v):
      MultilineField(widgetId("uisnap/defsrc"), v, "widget definition nim",
        width = 200, rows = 8, maxLines = 20)
    nodes.add Row([defF.withSizing(grow = 1, shrink = 1,
      limits = SizeLimits(min: px(0)))], gap = 0'px)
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
  Column(nodes, gap = 4'px)

widget InspectorHeader(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  ## pinned above the scroll area: name, origin, breadcrumb, tabs
  watches m.version, m.selectedTop, m.selectedCall, m.selectedPath, st.inspTab
  let ci = m.selectedCall.value
  let top = m.selectedTop.value
  let name = if ci >= 0 and ci < m.flatCalls.len: m.flatCalls[ci].name
             elif top >= 0 and top < m.doc.tops.len: m.doc.tops[top].widgetName
             else: "Inspector"
  let (foundEntry, entry) = findWidget(name)
  let origin = if name in m.projectWidgets: "project widget"
    elif foundEntry: "stdlib - " & entry.module
    else: "local definition"
  var nodes: seq[WidgetNode]
  nodes.add Label(name, size = 16, height = 22)
  nodes.add Label(origin, size = 12, muted = true, height = 16)
  let crumbs = breadcrumb(m)
  if crumbs.len > 0 and crumbs != name:
    nodes.add Label(crumbs, size = 12, muted = true, height = 18)
  let tabs = st.inspTab.bound(v):
    TabStrip("uisnap/insp", ["Props", "Events", "Children", "Source"], v)
  nodes.add tabs
  Column(nodes, gap = 3'px)

widget PropsForm(st: var EditorUiState, base: string) -> WidgetNode:
  ## the editable props of the currently selected call, one row per
  ## prop. Shared by the inspector Props tab (base "uisnap/prop") and
  ## the widget tree's inline expansion (base "uisnap/treeprop"): the
  ## base prefixes every field id so both mounts can coexist. Not a
  ## Region itself: it re-executes inside its parent's region, and
  ## each PropRowWidget region subscribes to its own cell.
  var nodes: seq[WidgetNode]
  if st.propRows.len == 0:
    nodes.add Label("No editable props.", size = 13, muted = true,
      height = 20)
  for i in 0 ..< st.propRows.len:
    nodes.add PropRowWidget(widgetId(base & "row/" &
      st.propRows[i].name), st, i, base)
  Column(nodes, gap = 5'px)

widget InspectorBody(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  ## the scroll area: root is the OvAuto column (filling scroller)
  watches m.selectedTop, m.selectedCall, m.selectedPath, m.version, st.inspTab
  var nodes: seq[WidgetNode]
  case st.inspTab.value
  of 0:
    nodes.add PropsForm(st, "uisnap/prop")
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
  Column(nodes, gap = 5'px,
    overflowY = OvAuto).withSizing(grow = 1, limits = SizeLimits(min: px(0)))

widget Inspector(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  Column([InspectorHeader(m, st), InspectorBody(m, st)],
    gap = 4'px, padding = 4'px).withSizing(
      grow = 1, limits = SizeLimits(min: px(0)))
