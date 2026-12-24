## inspector buffers: rebuild prop/event rows + source texts for the
## current selection (derived view state, lives in EditorUiState).

import std/[os, strutils]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ./[types, lookup, properties, widgetDef]

proc loadInspector*(m: var EditorModel; ui: var EditorUiState) =
  ui.propRows = @[]
  ui.eventRows = @[]
  let (okw, w0) = selectedWidget(m)
  if not okw:
    ui.callSource := ""
    ui.defSource := ""
    ui.defEditable = false
    ui.defOrigin = ""
    ui.defParamRows = @[]
    return
  var w = w0
  let el = selectedElem(m, w)
  ui.callSource := (if el == nil: "" else: nifToNim(el[].nif))
  var callName = w.name
  if el != nil:
    case el[]:
    of Call(name, _, _):
      callName = name
    else:
      discard
  if el != nil:
    let (found, entry) = findWidget(callName)
    for prop in callProperties(m, el[]):
      let cur = fieldText(prop)
      ui.propRows.add PropRow(name: prop.spec.name, kind: prop.kind,
        curText: cur, hasCur: prop.argument >= 0, isVar: prop.spec.typ.startsWith("var "),
        poolBool: poolBoolCall(prop.value).ok,
        value: watched(cur), onVal: watched(propBoolValue(prop)))
    ## events
    var evNames: seq[string]
    if found:
      for n in entry.events:
        if n notin evNames:
          evNames.add n
    for ev in callEvents(el[]):
      if ev.name notin evNames:
        evNames.add ev.name
    let existing = callEvents(el[])
    for n in evNames:
      var body = "discard"
      for ev in existing:
        if ev.name == n:
          body = stmtsText(ev.body)
          break
      ui.eventRows.add EventRow(name: n, body: watched(body))
  if ui.defName.len == 0:
    ui.defName = callName
  let defName = ui.defName
  var defTop: NifNode
  var defFound = false
  let fileIdx = m.defFileOf.getOrDefault(defName, -1)
  if fileIdx >= 0 and fileIdx < m.files.len:
    ui.defEditable = true
    var rel = m.files[fileIdx].path
    if m.projectRoot.len > 0:
      rel = relativePath(rel, m.projectRoot)
    ui.defOrigin = "project \u00b7 " & rel
    let d = if fileIdx == m.activeFile: m.doc else: m.files[fileIdx].doc
    ui.defSource := ""
    for t in d.tops:
      if t.isWidget and t.widgetName == defName:
        let defText = if t.dirty:
                        nifToNim(NifNode(tag: "stmts", children: @[t.nif]))
                      else: t.srcText
        ui.defSource := defText
        defTop = t.nif
        defFound = true
        break
  else:
    ui.defEditable = false
    let (hasEntry, ent) = findWidget(defName)
    ui.defOrigin = if hasEntry: "stdlib \u00b7 " & ent.module else: "unknown"
    ui.defSource := ""
  ## code-form buffers from the same top (rebuilt every load; rejected
  ## drafts overlay back on in loadCallFields)
  ui.defParamRows = @[]
  if defFound:
    let dv = widgetDefView(defTop)
    for p in dv.params:
      ui.defParamRows.add DefParamRow(name: p.name,
        kind: (if p.kind == Typed: "typed" else: "default"),
        nameCell: watched(p.name), typeCell: watched(p.typeText),
        defaultCell: watched(p.defaultText))
    var sel: Selection
    for f in dv.features:
      let fi = DefFeatures.find(f)
      if fi >= 0 and fi < 64: sel.incl fi
    ui.defFeatSel := sel
    ui.defRetIdx := ["WidgetNode", "bool", "void"].find(dv.returnText)
    ui.defCategoryText := dv.category
    ui.defReturnText := dv.returnText

proc loadCallFields*(m: var EditorModel; ui: var EditorUiState;
                     preserveRejected = false) =
  if not preserveRejected:
    ui.rejectedEdits.clear()
  let idx = m.selectedTop.value
  let ci = m.selectedCall.value
  if idx < 0 or ci < 0 or ci >= m.flatCalls.len:
    loadInspector(m, ui)
    if ui.defEditable:
      let key = (Definition, ui.defName)
      ui.defSource := ui.rejectedEdits.getOrDefault(key, ui.defSource.value)
    return
  if idx >= m.doc.tops.len or not m.doc.tops[idx].isWidget:
    loadInspector(m, ui)
    return
  var w = widgetView(m.doc, idx, m.knownWidgets)
  let el = selectedElem(m, w)
  if el != nil:
    let events = callEvents(el[])
    if events.len > 0:
      ui.eventName := events[0].name
      ui.eventBody := stmtsText(events[0].body)
  loadInspector(m, ui)
  # Refresh the committed values while keeping drafts that need fixing.
  for row in ui.propRows.mitems:
    if row.kind notin {PropKind.Bool, PropKind.Source}:
      row.value := ui.rejectedEdits.getOrDefault((Prop, row.name), row.value.value)
  for row in ui.eventRows.mitems:
    row.body := ui.rejectedEdits.getOrDefault((Event, row.name), row.body.value)
  for row in ui.defParamRows.mitems:
    row.nameCell := ui.rejectedEdits.getOrDefault(
      (DefParamName, row.name), row.nameCell.value)
    row.typeCell := ui.rejectedEdits.getOrDefault(
      (DefParamType, row.name), row.typeCell.value)
    row.defaultCell := ui.rejectedEdits.getOrDefault(
      (DefParamDefault, row.name), row.defaultCell.value)
  ui.defCategoryText := ui.rejectedEdits.getOrDefault(
    (DefCategory, ""), ui.defCategoryText.value)
  ui.defReturnText := ui.rejectedEdits.getOrDefault(
    (DefReturn, ""), ui.defReturnText.value)
  ui.callSource := ui.rejectedEdits.getOrDefault((InspectorFieldKind.Call, ""),
    ui.callSource.value)
  if ui.defEditable:
    ui.defSource := ui.rejectedEdits.getOrDefault((Definition, ui.defName),
      ui.defSource.value)
  for row in ui.propRows:
    if row.hasCur and row.kind != PropKind.Source:
      ui.propName := row.name
      ui.propValue := row.curText
      break
