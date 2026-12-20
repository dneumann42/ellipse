## uisnap project generator: writes a minimal ellipse application whose
## UI lives in <mod>/views.nim as RootView (base container widget),
## with an (initially empty) AppState preserved across hotload
## restarts via the plugnim reload lifecycle (unload/reload hooks).

import std/[os, strutils]
import ellipse/tool/[projects, templates]

export projects

const
  ellipseCheckout = currentSourcePath.parentDir.parentDir.parentDir.parentDir.parentDir.parentDir

  entrySource* = """import ellipse/applications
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
## so state survives every uisnap rebuild. (Model editor coming later.)

type
  AppState* = object

proc initAppState*(): AppState =
  AppState()
"""

  viewsSource* = """import ellipse/ui/widgets
import ./state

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

proc renderUisnapTemplate(source, name: string): string =
  result = source.replace("__MODULE__", moduleNameFor(name))
  result = renderTemplate(result, name)

type ProjectSource* = tuple[path, source: string]

proc uisnapRecord*(name: string): ProjectRecord =
  ProjectRecord(name: name, kind: "nim", lastOpened: nowEpoch(),
    entry: "src/" & moduleNameFor(name) & ".nim", binDir: defaultBinDir)

proc uisnapSources*(record: ProjectRecord): seq[ProjectSource] =
  let moduleDir = "src" / moduleNameFor(record.name)
  @[(record.entry, renderUisnapTemplate(entrySource, record.name)),
    (moduleDir / "state.nim", renderUisnapTemplate(stateSource, record.name)),
    (moduleDir / "views.nim", renderUisnapTemplate(viewsSource, record.name))]

proc writeUisnapLayout*(root: string; record: ProjectRecord;
                        sources: openArray[ProjectSource]; buildDir = "") =
  ## Populate a new project or a private preview directory.
  for file in sources:
    let path = root / file.path
    createDir(path.parentDir)
    writeFile(path, file.source)
  createDir(root / defaultBinDir)
  writeFile(root / defaultBinDir / ".gitkeep", "")
  var config = nimConfigSource(ellipseCheckout)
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
    writeFile(root / manifestFileName, manifestText(record))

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
