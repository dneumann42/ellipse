## inspector buffers: rebuild prop/event rows + source texts for the
## current selection (derived view state, lives in EditorUiState).

import std/[os, strutils]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ./[types, lookup, properties]

proc loadInspector*(m: var EditorModel; ui: var EditorUiState) =
  ui.propRows = @[]
  ui.eventRows = @[]
  let (okw, w0) = selectedWidget(m)
  if not okw:
    ui.callSource := ""
    return
  var w = w0
  let el = selectedElem(m, w)
  if el == nil:
    ui.callSource := ""
    return
  let callName = el[].callName
  ui.callSource := nifToNim(el[].nif)
  let (found, entry) = findWidget(callName)
  for prop in callProperties(m, el[]):
    let cur = fieldText(prop)
    ui.propRows.add PropRow(name: prop.spec.name, kind: prop.kind,
      curText: cur, hasCur: prop.argument >= 0, isVar: prop.spec.typ.startsWith("var "),
      value: watched(cur), onVal: watched(cur == "true"))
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
  ## definition source / origin
  if ui.defName.len == 0:
    ui.defName = callName
  let defName = ui.defName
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
        let defText = if t.dirty: nifToNim(t.nif) else: t.srcText
        ui.defSource := defText
        break
  else:
    ui.defEditable = false
    let (hasEntry, ent) = findWidget(defName)
    ui.defOrigin = if hasEntry: "stdlib \u00b7 " & ent.module else: "unknown"
    ui.defSource := ""

proc loadCallFields*(m: var EditorModel; ui: var EditorUiState) =
  let idx = m.selectedTop.value
  let ci = m.selectedCall.value
  if idx < 0 or ci < 0 or ci >= m.flatCalls.len:
    loadInspector(m, ui)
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
  for row in ui.propRows:
    if row.hasCur and row.kind != pkSource:
      ui.propName := row.name
      ui.propValue := row.curText
      break
