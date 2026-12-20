## model lifecycle: init, open a source buffer or file, save.
## Project/directory opening lives in controller/projectSession.nim
## because it also starts the hotload runtime.

import std/strutils
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ./[types, catalog, selection]

proc initEditorModel*(): EditorModel =
  EditorModel(path: watched(""), version: watched(0),
    selectedTop: watched(-1), selectedCall: watched(-1),
    selectedPath: watched(newSeq[int]()), previewWidget: watched(""),
    activeFile: -1, defFileOf: initTable[string, int]())

proc scanIds*(m: var EditorModel) =
  ## nextId must stay ahead of every uisnap/<n>-... id in the doc
  let text = renderDoc(m.doc)
  var i = 0
  while true:
    let j = text.find("uisnap/", i)
    if j < 0: break
    var k = j + 7
    var n = 0
    var any = false
    while k < text.len and text[k] in '0' .. '9':
      n = n * 10 + (ord(text[k]) - ord('0'))
      any = true
      inc k
    if any and n >= m.nextId:
      m.nextId = n + 1
    i = j + 7

proc openSource*(m: var EditorModel; ui: var EditorUiState; src, label: string) =
  let (doc, errors) = parseDoc(src, label)
  m.doc = doc
  classifyDoc(m.doc)
  m.errors = errors
  m.files = @[ProjectFile(path: label, doc: m.doc)]
  m.activeFile = 0
  m.projectRoot = ""
  m.projectName = ""
  m.projectEntry = ""
  m.dirty = false
  m.previewDirty = false
  rebuildDefs(m)
  m.path := label
  refreshKnown(m)
  scanIds(m)
  m.previewWidget := (if "RootView" in m.projectWidgets: "RootView"
                      elif m.projectWidgets.len > 0: m.projectWidgets[0]
                      else: "")
  m.status = label & ": " & $m.doc.tops.len & " tops, " &
    $definedWidgetNames(m.doc).len & " widgets" &
    (if errors.len > 0: ", " & $errors.len & " parse errors" else: "")
  var first = -1
  for i, t in m.doc.tops:
    if t.isWidget:
      if first < 0:
        first = i
      if t.widgetName == "RootView":
        first = i
        break
  selectTop(m, ui, first)
  bump(m)

proc openPath*(m: var EditorModel; ui: var EditorUiState; path: string) =
  try:
    openSource(m, ui, readFile(path), path)
  except CatchableError as err:
    m.status = "open failed: " & err.msg
    bump(m)

proc saveCurrent*(m: var EditorModel) =
  if m.isScratch or m.path.value.len == 0:
    m.status = "Choose a project folder to save."
    bump(m)
    return
  try:
    saveDoc(m.doc, m.path.value)
    if m.files.len > 0 and m.activeFile >= 0 and
        m.activeFile < m.files.len:
      m.files[m.activeFile].doc = m.doc
    m.dirty = false
    m.status = "saved " & m.path.value
  except CatchableError as err:
    m.status = "save failed: " & err.msg
  bump(m)
