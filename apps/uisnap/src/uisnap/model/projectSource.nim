## Whole-file edits share the same project documents as the visual editor.
import std/[os, strutils]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
from ellipse/serialization/files import writeFileAtomic
import ./[catalog, editor, selection, types]

proc projectFileLabel*(m: EditorModel; file: int): string =
  let path = m.files[file].path
  if m.projectRoot.len > 0: relativePath(path, m.projectRoot) else: path

proc projectModuleDir*(m: EditorModel): string =
  let idx = m.defFileOf.getOrDefault("RootView", m.activeFile)
  if idx in 0 ..< m.files.len: m.files[idx].path.parentDir else: ""

proc commitProjectSource*(m: var EditorModel; st: var EditorUiState;
                          file: int; path, source: string): string =
  let (parsed, errors) = parseDoc(source, path)
  if errors.len > 0:
    return errors[0]
  var doc = parsed
  classifyDoc(doc)
  if file < 0:
    for f in m.files:
      if cmpPaths(f.path, path) == 0:
        return "A module with that name already exists."
    if m.projectRoot.len > 0 and fileExists(path):
      return "A file already exists at " & path
  if m.projectRoot.len > 0:
    try:
      writeFileAtomic(path, source)
    except CatchableError as err:
      return "Could not save " & path & ". " & err.msg
  let selected = m.selectedTop.value
  let selectedName = if selected in 0 ..< m.doc.tops.len:
                       m.doc.tops[selected].widgetName
                     else: ""
  let selectedPath = m.selectedPath.value
  if file < 0:
    m.files.add ProjectFile(path: path, doc: doc)
  else:
    m.files[file].doc = doc
    if file == m.activeFile:
      m.doc = doc
  rebuildDefs(m)
  refreshKnown(m)
  if file == m.activeFile:
    var idx = -1
    for i, top in doc.tops:
      if top.isWidget and (idx < 0 or top.widgetName == selectedName):
        idx = i
        if top.widgetName == selectedName:
          break
    selectTop(m, st, idx)
    if idx >= 0 and doc.tops[idx].widgetName == selectedName:
      selectPath(m, st, selectedPath)
    scanIds(m)
  if m.previewWidget.value notin m.projectWidgets:
    m.previewWidget := (if "RootView" in m.projectWidgets: "RootView"
                        elif m.projectWidgets.len > 0: m.projectWidgets[0]
                        else: "")
  m.dirty = m.dirty or m.isScratch
  m.previewDirty = true
  m.mapDirty = true
  var remainingErrors: seq[string]
  for error in m.errors:
    if not error.startsWith(path & ": ") and m.files.len > 1:
      remainingErrors.add error
  m.errors = remainingErrors
  m.status = "Saved " & path
  bump(m)
  ""

proc selectSourceFile*(m: EditorModel; st: var EditorUiState; file: int) =
  st.sourceFile = file
  st.sourceBaseline = if file in 0 ..< m.files.len: renderDoc(m.files[file].doc)
                      else: ""
  st.sourceText := st.sourceBaseline
  st.sourceName := ""
  st.sourceError := ""

proc openProjectSource*(m: EditorModel; st: var EditorUiState) =
  selectSourceFile(m, st, m.activeFile)
  st.showProjectSource := true

proc saveProjectSource*(m: var EditorModel; st: var EditorUiState) =
  var path: string
  if st.sourceFile < 0:
    let name = st.sourceName.value.strip().changeFileExt("")
    if not name.validIdentifier() or '/' in st.sourceName.value or
        '\\' in st.sourceName.value or
        ('.' in st.sourceName.value and not st.sourceName.value.endsWith(".nim")):
      st.sourceError := "Enter a Nim module name, for example todoLogic."
      return
    path = projectModuleDir(m) / (name & ".nim")
  else:
    path = m.files[st.sourceFile].path
  let error = commitProjectSource(m, st, st.sourceFile, path, st.sourceText.value)
  if error.len == 0:
    selectSourceFile(m, st, if st.sourceFile < 0: m.files.high else: st.sourceFile)
  else:
    st.sourceError := error
