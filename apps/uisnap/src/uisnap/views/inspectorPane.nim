## Inspector tabs for properties, events, children and source.

import std/[hashes, sequtils, strutils]
import ellipse/ui/widgets
import ./[lengthField, enumField, paddingField, glyphField]
import ../model/[types, properties, editing, widgetDef]
import ./codeForm
import ../model/selection
import ../controller/inspectorEdits

widget PropRowWidget(st: var EditorUiState, index: int,
                         base: string) -> WidgetNode {.Focusable, Region.}:
  ## Focusable id (call site, by prop name) keys this region by name,
  ## not sibling index - stale regions can't own prop/<name> twice
  let rowName = st.propRows[index].name
  let kind = st.propRows[index].kind
  var field: WidgetNode
  if st.propRows[index].poolBool:
    field = st.debouncedField(st.propRows[index].onVal, (ifProp, rowName), v):
      Checkbox(widgetId(base & "bool/" & rowName), rowName, v)
  elif st.propRows[index].isVar or kind == pkSource:
    let value = st.propRows[index].curText
    field = Label(if value.len > 0: value else: "See Source", size = 13,
      height = 24, muted = true)
  elif kind == pkBool:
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
  elif kind == pkGlyph:
    field = st.debouncedField(st.propRows[index].value, (ifProp, rowName), v):
      GlyphField(widgetId(base & "/" & rowName), v, st.glyphScroll, width = 170)
  else:
    let hint = case kind
      of pkInt: "Whole number"
      of pkFloat, pkFloat32: "Number"
      else: "Text"
    field = st.debouncedField(st.propRows[index].value, (ifProp, rowName), v):
      TextField(widgetId(base & "/" & rowName), v, hint, width = 170)
  Row(gap = 6'px):
    Label(rowName, size = 13, height = 24)
    insert field.withSizing(grow = 1, shrink = 1,
      limits = SizeLimits(min: px(0)))
widget EventRowWidget(st: var EditorUiState, index: int) -> WidgetNode {.Focusable, Region.}:
  let evName = st.eventRows[index].name
  let bodyF = st.debouncedField(st.eventRows[index].body, (ifEvent, evName), v):
    MultilineField(widgetId("uisnap/ev/" & evName), v,
      "handler nim", width = 200, rows = 3, maxLines = 8)
  Column(gap = 4'px):
    Label("event " & evName, size = 13, height = 20)
    Row(gap = 0'px):
      insert bodyF.withSizing(grow = 1, shrink = 1,
        limits = SizeLimits(min: px(0)))

widget ChildrenTab(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  emits ChildSelectRequested(path: seq[int])
  emits ChildMoveRequested(path: seq[int], dir: int)
  emits ChildDeleteRequested(path: seq[int])
  Column(gap = 4'px):
    let path = m.selectedPath.value
    if path.len > 1:
      var parentPicked = false
      let parent = Button(widgetId("uisnap/inspect-parent"), "Select parent"):
        event Pressed:
          parentPicked = true
      if parentPicked:
        emit ChildSelectRequested(path: path[0 .. ^2])
      insert parent
    let kids = childRows(m)
    if kids.len == 0:
      Label("No children. Drop widgets onto this container.",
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
      Row(gap = 4'px):
        insert selBtn.withSizing(grow = 1, shrink = 1,
          limits = SizeLimits(min: px(0)))
        insert upBtn
        insert downBtn
        insert delBtn
widget SourceTab(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  watches st.defRaw, m.version
  let (foundTop, topNif) = defTopNif(m, st.defName)
  let dv = if foundTop: widgetDefView(topNif) else:
    WidgetDefView(ok: false, reason: "definition unavailable")
  let showForm = st.defEditable and dv.ok and not st.defRaw.value
  var cfNode: WidgetNode
  var rawBtn: WidgetNode
  var formBtn: WidgetNode
  var defF: WidgetNode
  if showForm:
    cfNode = CodeForm(m, st)
    var rawToggled = false
    rawBtn = Button(widgetId("uisnap/defraw"), "Raw source"):
      event Pressed:
        rawToggled = true
    if rawToggled:
      st.defRaw := true
  elif st.defEditable:
    defF = st.debouncedField(st.defSource, (ifDefinition, st.defName), v):
      MultilineField(widgetId("uisnap/defsrc"), v, "widget definition nim",
        width = 200, rows = 8, maxLines = 20)
    if dv.ok:
      var formToggled = false
      formBtn = Button(widgetId("uisnap/deffrom"), "Code form"):
        event Pressed:
          formToggled = true
      if formToggled:
        st.defRaw := false
  Column(gap = 4'px):
    if m.selectedCall.value >= 0:
      let callF = st.debouncedField(st.callSource, (ifCall, ""), v):
        MultilineField(widgetId("uisnap/callsrc"), v, "widget call nim",
          width = 200, rows = 5, maxLines = 12)
      Label("Call source", size = 13, height = 20)
      Row(gap = 0'px):
        insert callF.withSizing(grow = 1, shrink = 1,
          limits = SizeLimits(min: px(0)))
    Label("Definition: " & st.defName, size = 13, height = 20)
    Label(st.defOrigin, size = 12, muted = true, height = 18)
    if st.defEditable:
      if showForm:
        Row(gap = 4'px):
          insert rawBtn
        insert cfNode.withSizing(grow = 1, shrink = 1,
          limits = SizeLimits(min: px(0)))
      else:
        if dv.ok:
          Row(gap = 4'px):
            insert formBtn
        Row(gap = 0'px):
          insert defF.withSizing(grow = 1, shrink = 1,
            limits = SizeLimits(min: px(0)))
    else:
      let (hasEnt, ent) = findWidget(st.defName)
      if hasEnt:
        Label("module: " & ent.module, size = 12, muted = true, height = 18)
        Label("category: " & ent.category, size = 12, muted = true, height = 18)
        Label("features: " & ent.features.join(", "), size = 12, muted = true, height = 18)
        Label("params: " & ent.params.mapIt(it.name).join(", "), size = 12, muted = true, height = 18)
        Label("events: " & ent.events.join(", "), size = 12, muted = true, height = 18)
      Label("Standard library definitions are read-only. " &
        "You can still edit every call site in your project.",
        size = 12, muted = true, height = 32)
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
  Column(gap = 3'px):
    Label(name, size = 16, height = 22)
    Label(origin, size = 12, muted = true, height = 16)
    let crumbs = breadcrumb(m)
    if crumbs.len > 0 and crumbs != name:
      Label(crumbs, size = 12, muted = true, height = 18)
    let tabs = st.inspTab.bound(v):
      TabStrip("uisnap/insp", ["Props", "Events", "Children", "Source"], v)
    insert tabs

widget PropsForm(st: var EditorUiState, base: string) -> WidgetNode:
  ## the editable props of the currently selected call, one row per
  ## prop. Shared by the inspector Props tab (base "uisnap/prop") and
  ## the widget tree's inline expansion (base "uisnap/treeprop"): the
  ## base prefixes every field id so both mounts can coexist. Not a
  ## Region itself: it re-executes inside its parent's region, and
  ## each PropRowWidget region subscribes to its own cell.
  Column(gap = 5'px):
    if st.propRows.len == 0:
      Label("No editable props.", size = 13, muted = true,
        height = 20)
    for i in 0 ..< st.propRows.len:
      PropRowWidget(widgetId(base & "row/" &
        st.propRows[i].name), st, i, base)

widget InspectorBody(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  ## the scroll area: root is the OvAuto column (filling scroller)
  watches m.selectedTop, m.selectedCall, m.selectedPath, m.version, st.inspTab
  Column(gap = 5'px, overflowY = OvAuto, grow = 1,
    limits = SizeLimits(min: px(0))):
    case st.inspTab.value
    of 0:
      PropsForm(st, "uisnap/prop")
    of 1:
      if st.eventRows.len == 0:
        Label("No events.", size = 13, muted = true, height = 20)
      for i in 0 ..< st.eventRows.len:
        EventRowWidget(widgetId("uisnap/evrow/" &
          st.eventRows[i].name), st, i)
    of 2:
      ChildrenTab(m, st)
    else:
      SourceTab(m, st)

widget Inspector(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  Column(gap = 4'px, padding = 4'px, grow = 1,
    limits = SizeLimits(min: px(0))):
    InspectorHeader(m, st)
    InspectorBody(m, st)
