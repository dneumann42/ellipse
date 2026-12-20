## Load project documents and manage their canvas and save destinations.

import std/[algorithm, os, strutils, tempfiles]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ../model/[types, editor, catalog, selection]
import ./runtime
import ../model/project

proc loadProject(m: var EditorModel; ui: var EditorUiState;
                 record: ProjectRecord; sources: openArray[ProjectSource]) =
  m.files = @[]
  m.errors = @[]
  for file in sources:
    let (doc, errors) = parseDoc(file.source, file.path)
    var d = doc
    classifyDoc(d)
    m.files.add ProjectFile(path: file.path, doc: d)
    for er in errors:
      m.errors.add(file.path & ": " & er)
  m.projectRoot = record.path
  m.projectName = record.name
  m.projectEntry = record.entry
  m.dirty = false
  m.previewDirty = false
  m.nextId = 0
  m.varSlot = 0
  rebuildDefs(m)
  let defaultRoot = if "RootView" in m.projectWidgets: "RootView"
                    elif m.projectWidgets.len > 0: m.projectWidgets[0]
                    else: ""
  m.previewWidget := defaultRoot
  let viewsIdx = m.defFileOf.getOrDefault(defaultRoot, 0)
  m.activeFile = viewsIdx
  m.doc = m.files[viewsIdx].doc
  m.path := m.files[viewsIdx].path
  refreshKnown(m)
  scanIds(m)
  var topIdx = -1
  for i, t in m.doc.tops:
    if t.isWidget and t.widgetName == defaultRoot:
      topIdx = i
      break
  if topIdx < 0:
    for i, t in m.doc.tops:
      if t.isWidget:
        topIdx = i
        break
  selectTop(m, ui, topIdx)
  ui.drag = DragState()
  ui.dragPreview = DragPreview()
  ui.dragDropKind = dragNone
  ui.dragDropPath.setLen(0)
  ui.canvasPressActive = false
  m.mapDirty = true

proc setupPreviewCopy(m: var EditorModel; rt: var HotloadRuntime;
                      record: ProjectRecord) =
  ## run the canvas preview from a private copy of the sources so
  ## the harness can point the canvas at any single widget without
  ## touching project files; edits autosave to the real files and
  ## syncPreview mirrors them (plus the harness) into the copy
  try:
    rt.previewBuild = createTempDir("uisnap-build-", "")
    # Keep the preview source on tmpfs where available. Executables
    # live separately because /dev/shm is often mounted noexec.
    when defined(linux):
      try:
        rt.previewRoot = createTempDir("uisnap-preview-", "", "/dev/shm")
      except OSError:
        discard
    if rt.previewRoot.len == 0:
      rt.previewRoot = createTempDir("uisnap-preview-", "")
    var sources: seq[ProjectSource]
    for f in m.files:
      sources.add (previewRelPath(m, f.path), renderDoc(f.doc))
    writeUisnapLayout(rt.previewRoot, record, sources, rt.previewBuild)
    m.previewDirty = true
    syncPreview(rt, m)
    startRuntime(rt, rt.previewRoot, record.entry)
  except CatchableError as err:
    stopRuntime(rt)
    m.status &= " \u2014 preview unavailable: " & err.msg

proc startProjectRuntime(m: var EditorModel; rt: var HotloadRuntime) =
  var record = uisnapRecord(m.projectName)
  record.entry = m.projectEntry
  setupPreviewCopy(m, rt, record)

proc openProject*(m: var EditorModel; ui: var EditorUiState;
                  rt: var HotloadRuntime; dir: string): bool =
  let (ok, record, err) = detectProject(dir)
  if not ok:
    m.status = "open failed: " & err
    bump(m)
    return false
  var nimFiles: seq[string]
  let srcDir = record.path / "src"
  if dirExists(srcDir):
    for path in walkDirRec(srcDir):
      if path.endsWith(".nim"):
        nimFiles.add path
  nimFiles.sort()
  if nimFiles.len == 0 and fileExists(record.path / record.entry):
    nimFiles.add(record.path / record.entry)
  var sources: seq[ProjectSource]
  for path in nimFiles:
    try:
      sources.add (path, readFile(path))
    except CatchableError:
      continue
  if sources.len == 0:
    m.status = "open failed: no readable .nim files under " & record.path
    bump(m)
    return false
  stopRuntime(rt)
  loadProject(m, ui, record, sources)
  m.status = "opened " & record.name & " (" & $m.files.len & " files, " &
    $m.projectWidgets.len & " project widgets)"
  startProjectRuntime(m, rt)
  bump(m)
  true

proc openScratchProject*(m: var EditorModel; ui: var EditorUiState;
                         rt: var HotloadRuntime; name = "scratch") =
  let projectName = name.strip
  let (ok, error) = validProjectName(projectName)
  if not ok:
    m.status = "create failed: " & error
    bump(m)
    return
  stopRuntime(rt)
  let record = uisnapRecord(projectName)
  let sources = uisnapSources(record)
  loadProject(m, ui, record, sources)
  m.status = "Drag widgets onto the canvas or click one in the finder."
  setupPreviewCopy(m, rt, record)
  ui.showNewForm := false
  bump(m)

proc saveScratchProject*(m: var EditorModel; ui: var EditorUiState;
                         rt: var HotloadRuntime; destination: string): bool =
  if not m.isScratch:
    return false
  let root = canonicalDir(destination)
  if root.len == 0 or not dirExists(root.parentDir):
    m.status = "save failed: choose a new folder inside an existing folder"
    bump(m)
    return false
  var sources: seq[ProjectSource]
  for file in m.files:
    sources.add (file.path, renderDoc(file.doc))
  let error = writeNewUisnapProject(root, uisnapRecord(m.projectName), sources)
  if error.len > 0:
    m.status = "save failed: " & error
    bump(m)
    return false
  stopRuntime(rt)
  m.projectRoot = root
  for file in m.files.mitems:
    file.path = root / file.path
  m.path := m.files[m.activeFile].path
  m.dirty = false
  m.previewDirty = false
  m.status = "saved " & root
  ui.showNewForm := false
  startProjectRuntime(m, rt)
  bump(m)
  true

proc createProject*(m: var EditorModel; ui: var EditorUiState;
                    rt: var HotloadRuntime) =
  if ui.newParent.value.strip.len == 0:
    openScratchProject(m, ui, rt, ui.newName.value)
    return
  let (ok, error, root) = forgeUisnapProject(ui.newName.value, ui.newParent.value)
  if not ok:
    m.status = "create failed: " & error
    bump(m)
    return
  ui.showNewForm := false
  discard openProject(m, ui, rt, root)
