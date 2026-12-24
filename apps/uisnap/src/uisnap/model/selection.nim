## selection: flatten the selected widget's call tree, track the
## selected call path, switch open project files.

import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ./[types, lookup, inspector, catalog, previewHarness]

proc flattenInto(e: UiElem; path: seq[int]; depth: int; dest: var seq[FlatCall]) =
  case e:
  of Call(name, children, _):
    dest.add FlatCall(name: name, depth: depth, path: path)
    for i, c in children:
      flattenInto(c, path & i, depth + 1, dest)
  else:
    discard

proc refreshFlat*(m: var EditorModel) =
  m.flatCalls = @[]
  let idx = m.selectedTop.value
  if idx < 0 or idx >= m.doc.tops.len or not m.doc.tops[idx].isWidget:
    return
  let w = widgetView(m.doc, idx, m.knownWidgets)
  for i, el in w.body:
    flattenInto(el, @[i], 0, m.flatCalls)
  if m.flatCalls.len > 0:
    let sp = m.selectedPath.value
    var found = -1
    for i, fc in m.flatCalls:
      if fc.path == sp:
        found = i
        break
    if found >= 0:
      m.selectedCall := found
    else:
      m.selectedPath := m.flatCalls[0].path
      m.selectedCall := 0

proc selectPath*(m: var EditorModel; ui: var EditorUiState; path: seq[int]) =
  if path.len == 0:
    return
  let (okw, w) = selectedWidget(m)
  if not okw:
    return
  let (exists, _) = elemAtSafe(w, path)
  if not exists:
    return
  m.selectedPath := path
  m.mapDirty = true
  ui.defName = ""
  ui.defFormOpen := ""
  ui.defFormAnchor := ""
  refreshFlat(m)
  loadCallFields(m, ui)

proc selectTop*(m: var EditorModel; ui: var EditorUiState; idx: int) =
  m.selectedTop := idx
  m.mapDirty = true
  m.selectedCall := -1
  m.selectedPath := newSeq[int]()
  ui.defName = ""
  ui.defFormOpen := ""
  ui.defFormAnchor := ""
  ui.rawText := ""
  if idx >= 0 and idx < m.doc.tops.len and not m.doc.tops[idx].isWidget:
    ui.rawText := nifToNim(m.doc.tops[idx].nif)
  refreshFlat(m)
  loadCallFields(m, ui)

proc switchToFile*(m: var EditorModel; ui: var EditorUiState; fileIdx: int;
                  selectWidget = "") =
  if fileIdx < 0 or fileIdx >= m.files.len or fileIdx == m.activeFile:
    if selectWidget.len > 0:
      for i, t in m.doc.tops:
        if t.isWidget and t.widgetName == selectWidget:
          selectTop(m, ui, i)
          break
    return
  m.files[m.activeFile].doc = m.doc
  m.activeFile = fileIdx
  m.doc = m.files[fileIdx].doc
  m.path := m.files[fileIdx].path
  classifyDoc(m.doc)
  refreshKnown(m)
  var topIdx = -1
  for i, t in m.doc.tops:
    if t.isWidget and t.widgetName == selectWidget:
      topIdx = i
      break
  if topIdx < 0:
    for i, t in m.doc.tops:
      if t.isWidget and t.widgetName == "RootView":
        topIdx = i
        break
  if topIdx < 0:
    for i, t in m.doc.tops:
      if t.isWidget:
        topIdx = i
        break
  selectTop(m, ui, topIdx)

proc selectRoot*(m: var EditorModel; ui: var EditorUiState; name: string) =
  ## the finder root picker: edit this widget and put it on the canvas
  let fileIdx = m.defFileOf.getOrDefault(name, -1)
  if fileIdx >= 0:
    switchToFile(m, ui, fileIdx, name)
    setPreviewWidget(m, name)
    bump(m)

proc childRows*(m: EditorModel): seq[tuple[name: string, path: seq[int]]] =
  let sel = m.selectedPath.value
  for fc in m.flatCalls:
    if sel.len == 0:
      if fc.path.len == 1:
        result.add (fc.name, fc.path)
    elif fc.path.len == sel.len + 1 and fc.path[0 .. ^2] == sel:
      result.add (fc.name, fc.path)

proc breadcrumb*(m: EditorModel): string =
  let sel = m.selectedPath.value
  for i in 1 .. sel.len:
    let prefix = sel[0 ..< i]
    for fc in m.flatCalls:
      if fc.path == prefix:
        if result.len > 0:
          result.add " > "
        result.add fc.name
        break
