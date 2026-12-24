## uisnap project generator: writes a minimal ellipse application whose
## UI lives in <mod>/views.nim as RootView (base container widget),
## with an (initially empty) AppState preserved across hotload
## restarts via the plugnim reload lifecycle (unload/reload hooks).

import std/[os, strutils]
import ellipse/tool/[projects, templates]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ./lookup

export projects

const
  EllipseCheckout = currentSourcePath.parentDir.parentDir.parentDir.parentDir.parentDir.parentDir

  EntrySource* = """import ellipse/applications
import ellipse/streaming/serverPlugin
import __MODULE__/state
import __MODULE__/views

plugin App:
  var appState = initAppState()

  proc load(appData: var ApplicationDataManager, config: ApplicationConfig) {.order: 10.} =
    discard registerSchema[AppState](appData.schemas(), "appState", 1)

  proc unload(appData: var ApplicationDataManager, appState: var AppState) =
    try:
      appData.saveSection("appState", appState)
    except SerializationError as err:
      stderr.writeLine("uisnap-app: state save failed: " & err.msg)

  proc reload(appData: var ApplicationDataManager, appState: var AppState) =
    try:
      if appData.hasSection("appState"):
        appState = appData.loadSection("appState", AppState)
    except SerializationError as err:
      stderr.writeLine("uisnap-app: state restore failed, using defaults: " & err.msg)

  proc load(app: var Application) =
    discard app.setWindowTitle("__NAME__")

  proc buildUi(ui: var WidgetUi, root: var WidgetNode, appState: var AppState) =
    root = ui.build:
      RootView(appState)

when isMainModule:
  startApplication(ApplicationConfig(applicationId: "__NAME__",
    title: "__NAME__", size: vec2(1280, 720)))
"""

  stateSource* = """## Application state for __NAME__.
## Add fields here; they are saved on unload and restored on reload,
## so state survives uisnap rebuilds. Edit fields from the Models dialog.

type
  AppState* = object

proc initAppState*(): AppState =
  AppState()
"""

  boolInitHelperSource* = """var uisnapVarBoolInits: seq[bool]
proc uisnapVarBoolInit(slot: int, initial: bool): var bool =
  if slot >= uisnapVarBoolInits.len:
    uisnapVarBoolInits.setLen(slot + 1)
  if slot >= uisnapVarBools.len:
    uisnapVarBools.setLen(slot + 1)
  if not uisnapVarBoolInits[slot]:
    uisnapVarBoolInits[slot] = true
    uisnapVarBools[slot] = initial
  uisnapVarBools[slot]

"""

  viewsSource* = """import chroma
import ellipse/ui/widgets
import ./state
import ./customWidgets

## Editor-generated state pools: a widget dropped from the uisnap
## finder receives one pool slot per var parameter, so it compiles
## and paints without hand-written backing fields. Slot values
## reset when the preview rebuilds.
var uisnapVarBools: seq[bool]
proc uisnapVarBool(slot: int): var bool =
  if slot >= uisnapVarBools.len:
    uisnapVarBools.setLen(slot + 1)
  uisnapVarBools[slot]

""" & boolInitHelperSource & """var uisnapVarInts: seq[int]
proc uisnapVarInt(slot: int): var int =
  if slot >= uisnapVarInts.len:
    uisnapVarInts.setLen(slot + 1)
  uisnapVarInts[slot]

var uisnapVarFloats: seq[float]
proc uisnapVarFloat(slot: int): var float =
  if slot >= uisnapVarFloats.len:
    uisnapVarFloats.setLen(slot + 1)
  uisnapVarFloats[slot]

var uisnapVarFloat32s: seq[float32]
proc uisnapVarFloat32(slot: int): var float32 =
  if slot >= uisnapVarFloat32s.len:
    uisnapVarFloat32s.setLen(slot + 1)
  uisnapVarFloat32s[slot]

var uisnapVarStrings: seq[string]
proc uisnapVarString(slot: int): var string =
  if slot >= uisnapVarStrings.len:
    uisnapVarStrings.setLen(slot + 1)
  uisnapVarStrings[slot]

var uisnapVarColors: seq[Color]
proc uisnapVarColor(slot: int): var Color =
  if slot >= uisnapVarColors.len:
    uisnapVarColors.setLen(slot + 1)
  uisnapVarColors[slot]

var uisnapVarScrollPositions: seq[ScrollPosition]
proc uisnapVarScrollPosition(slot: int): var ScrollPosition =
  if slot >= uisnapVarScrollPositions.len:
    uisnapVarScrollPositions.setLen(slot + 1)
  uisnapVarScrollPositions[slot]

var uisnapVarPalettes: seq[Palette]
proc uisnapVarPalette(slot: int): var Palette =
  if slot >= uisnapVarPalettes.len:
    uisnapVarPalettes.setLen(slot + 1)
  uisnapVarPalettes[slot]

var uisnapVarSelections: seq[Selection]
proc uisnapVarSelection(slot: int): var Selection =
  if slot >= uisnapVarSelections.len:
    uisnapVarSelections.setLen(slot + 1)
  uisnapVarSelections[slot]

var uisnapVarSeqStrings: seq[seq[string]]
proc uisnapVarSeqString(slot: int): var seq[string] =
  if slot >= uisnapVarSeqStrings.len:
    uisnapVarSeqStrings.setLen(slot + 1)
  uisnapVarSeqStrings[slot]

var uisnapVarTreeDragStates: seq[TreeDragState]
proc uisnapVarTreeDragState(slot: int): var TreeDragState =
  if slot >= uisnapVarTreeDragStates.len:
    uisnapVarTreeDragStates.setLen(slot + 1)
  uisnapVarTreeDragStates[slot]

var uisnapVarTreeEditorStates: seq[TreeEditorState]
proc uisnapVarTreeEditorState(slot: int): var TreeEditorState =
  if slot >= uisnapVarTreeEditorStates.len:
    uisnapVarTreeEditorStates.setLen(slot + 1)
  if uisnapVarTreeEditorStates[slot].isNil:
    uisnapVarTreeEditorStates[slot] = TreeEditorState()
  uisnapVarTreeEditorStates[slot]

widget BaseContainer(id: WidgetId,
                     children: openArray[WidgetNode]) -> WidgetNode {.category = "project", Container, Region.}:
  currentUi().gui.build:
    Column(gap = 8'px, padding = 20'px):
      for child in children:
        insert child

widget RootView(appState: var AppState) -> WidgetNode {.category = "project", Region.}:
  BaseContainer(widgetId("uisnap/0-base")):
    Label("New project - drag widgets onto me", size = 18, height = 28)
"""

proc customWidgetsSource*(stems: openArray[string]): string =
  ## consolidation module: imports and re-exports every widget that
  ## lives in its own file in the project module folder, so views
  ## code gets every custom widget by name
  result = "## Generated by uisnap: every custom widget in this project.\n" &
    "## Do not edit by hand; uisnap rewrites this file when widgets\n" &
    "## are created, renamed or moved.\n"
  if stems.len == 0:
    return
  for stem in stems:
    result.add "import ./" & stem & "\n"
  result.add "\nexport " & stems.join(", ") & "\n"

proc renderUisnapTemplate(source, name: string): string =
  result = source.replace("__MODULE__", moduleNameFor(name))
  result = renderTemplate(result, name)

type ProjectSource* = tuple[path, source: string]

proc uisnapRecord*(name: string): ProjectRecord =
  ProjectRecord(name: name, kind: "nim", lastOpened: nowEpoch(),
    entry: "src/" & moduleNameFor(name) & ".nim", binDir: DefaultBinDir)

proc uisnapSources*(record: ProjectRecord): seq[ProjectSource] =
  let moduleDir = "src" / moduleNameFor(record.name)
  @[(record.entry, renderUisnapTemplate(EntrySource, record.name)),
    (moduleDir / "state.nim", renderUisnapTemplate(stateSource, record.name)),
    (moduleDir / "customWidgets.nim", customWidgetsSource([])),
    (moduleDir / "views.nim", renderUisnapTemplate(viewsSource, record.name))]

proc cloneNif(n: NifNode): NifNode =
  result = n
  result.children = @[]
  for c in n.children:
    result.children.add cloneNif(c)

proc hasWidgetIdParam(name: string): bool =
  let (found, entry) = findWidget(name)
  if not found:
    return false
  for p in entry.params:
    if p.name == "id" and (p.typ == "WidgetId" or
        p.defaultText == "WidgetId()"):
      return true
  false

proc injectMapIdsWalk(el: var UiElem; path: seq[int]) =
  case el:
  of Call(callName, children, _):
    if explicitIdOf(el).len == 0 and hasWidgetIdParam(callName):
      discard setPropText(el, "id",
        "widgetId(\"" & elemMapId(el, path) & "\")")
    for i in 0 ..< children.len:
      injectMapIdsWalk(children[i], path & i)
  else:
    discard

proc renderDocPreview*(doc: Doc; previewName: string;
                       knownWidgets: openArray[string]): string =
  ## preview-copy render of a doc: identical to renderDoc except
  ## the preview widget body carries selection-map ids (elemMapId)
  ## on id-capable calls that lack an explicit one, so the real
  ## app boxes resolve through the same map the optimistic canvas
  ## uses. Saved docs never see the injection (clone first).
  var copy = doc
  for t in copy.tops.mitems:
    t.nif = cloneNif(t.nif)
  classifyDoc(copy)
  let target = if previewName.len > 0: previewName else: "RootView"
  for i, t in copy.tops:
    if t.isWidget and t.widgetName == target:
      var w = widgetView(copy, i, @knownWidgets)
      for j in 0 ..< w.body.len:
        injectMapIdsWalk(w.body[j], @[j])
      commitWidget(copy, w)
      copy.tops[i].dirty = true
      break
  renderDoc(copy)

proc writeUisnapLayout*(root: string; record: ProjectRecord;
                        sources: openArray[ProjectSource]; buildDir = "") =
  ## Populate a new project or a private preview directory.
  var rendered: seq[ProjectSource] = @sources
  if buildDir.len > 0:
    ## preview copies carry selection-map ids (renderDocPreview);
    ## real project writes (buildDir == "") keep the source clean
    for s in rendered.mitems:
      if s.path.endsWith("views.nim"):
        let (parsed, errs) = parseDoc(s.source, s.path)
        if errs.len == 0:
          s.source = renderDocPreview(parsed, "RootView", @[])
  for file in rendered:
    let path = root / file.path
    createDir(path.parentDir)
    writeFile(path, file.source)
  createDir(root / DefaultBinDir)
  writeFile(root / DefaultBinDir / ".gitkeep", "")
  var config = nimConfigSource(EllipseCheckout)
  if buildDir.len > 0:
    config.add "\nswitch(\"nimcache\", " & (buildDir / "nimcache").escape & ")\n"
  writeFile(root / "config.nims", config)
  if buildDir.len == 0:
    writeFile(root / ".gitignore", "bin/\n.nimcache/\n")
    writeFile(root / (record.name & ".nimble"), nimbleSource(record.name))
    writeFile(root / "README.md",
      "# " & record.name & "\n\nEllipse application built with uisnap. " &
      "Open this folder in uisnap to edit the UI in src/" & moduleNameFor(record.name) &
      "/views.nim.\n\n## Run\n\n    nimble run    # or: nimble hotload\n")
    writeFile(root / ManifestFileName, manifestText(record))

proc writeNewUisnapProject*(root: string; record: ProjectRecord;
                           sources: openArray[ProjectSource]): string =
  ## Reserve the destination before writing so an existing project stays intact.
  try:
    if existsOrCreateDir(root):
      return "A project already exists at " & root
    try:
      writeUisnapLayout(root, record, sources)
    except CatchableError:
      try: removeDir(root)
      except OSError: discard
      raise
  except CatchableError as err:
    return err.msg

proc forgeUisnapProject*(name, parent: string):
    tuple[ok: bool, error: string, root: string] =
  ## create a uisnap project under parent; returns its root dir
  let problems = forgeProblems(parent, name)
  if problems.len > 0:
    return (false, problems[0], "")
  let root = canonicalDir(parent.strip) / name.strip
  let record = uisnapRecord(name.strip)
  let error = writeNewUisnapProject(root, record, uisnapSources(record))
  if error.len > 0:
    return (false, error, "")
  (true, "", root)
