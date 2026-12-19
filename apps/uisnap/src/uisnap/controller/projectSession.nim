## project sessions: open/create a project directory into the
## model and start its canvas runtime. Called from the plugin load
## hook and from EditorApp's event handlers.

import std/[algorithm, os, strutils]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ../model/[types, editor, catalog, selection]
import ./runtime
import ../model/project

proc openProject*(m: var EditorModel; ui: var EditorUiState;
                  rt: var HotloadRuntime; dir: string): bool =
  let (ok, record, err) = detectProject(dir)
  if not ok:
    m.status = "open failed: " & err
    bump(m)
    return false
  stopRuntime(rt)
  m.files = @[]
  m.errors = @[]
  var nimFiles: seq[string]
  let srcDir = record.path / "src"
  if dirExists(srcDir):
    for p in walkDirRec(srcDir):
      if p.endsWith(".nim"):
        nimFiles.add p
  nimFiles.sort()
  if nimFiles.len == 0 and fileExists(record.path / record.entry):
    nimFiles.add(record.path / record.entry)
  for f in nimFiles:
    var src: string
    try:
      src = readFile(f)
    except CatchableError:
      continue
    let (doc, errors) = parseDoc(src, f)
    var d = doc
    classifyDoc(d)
    m.files.add ProjectFile(path: f, doc: d)
    for er in errors:
      m.errors.add(f & ": " & er)
  if m.files.len == 0:
    m.status = "open failed: no .nim files under " & record.path
    bump(m)
    return false
  m.projectRoot = record.path
  m.projectName = record.name
  m.projectEntry = record.entry
  rebuildDefs(m)
  var viewsIdx = m.defFileOf.getOrDefault("RootView", 0)
  if viewsIdx < 0 or viewsIdx >= m.files.len:
    viewsIdx = 0
  m.activeFile = viewsIdx
  m.doc = m.files[viewsIdx].doc
  m.path := m.files[viewsIdx].path
  classifyDoc(m.doc)
  refreshKnown(m)
  scanIds(m)
  var topIdx = -1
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
  startRuntime(rt, record.path, record.entry)
  m.status = "opened " & record.name & " (" & $m.files.len & " files, " &
    $m.projectWidgets.len & " project widgets)"
  bump(m)
  true

proc createProject*(m: var EditorModel; ui: var EditorUiState;
                    rt: var HotloadRuntime) =
  let (ok, error, root) = forgeUisnapProject(ui.newName.value, ui.newParent.value)
  if not ok:
    m.status = "create failed: " & error
    bump(m)
    return
  ui.showNewForm := false
  discard openProject(m, ui, rt, root)
