## uisnap project generator: writes a minimal ellipse application whose
## UI lives in <mod>/views.nim as RootView (base container widget),
## with an (initially empty) AppState preserved across hotload
## restarts via the plugnim reload lifecycle (unload/reload hooks).

import std/[os, strutils]
import ellipse/tool/[projects, templates]

export projects

const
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

  proc draw(ui: var WidgetUi, root: var WidgetNode, appState: var AppState) =
    root = currentUi().gui.build:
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
    column(children, gap = 8'px, padding = 20'px)

widget RootView(appState: var AppState) -> WidgetNode {.category = "project", Region.}:
  BaseContainer(widgetId("uisnap/0-base")):
    Label("New project - drag widgets onto me", size = 18, height = 28)
"""

proc renderUisnapTemplate(source, name: string): string =
  result = source.replace("__MODULE__", moduleNameFor(name))
  result = renderTemplate(result, name)

proc forgeUisnapProject*(name, parent: string):
    tuple[ok: bool, error: string, root: string] =
  ## create a uisnap project under parent; returns its root dir
  let problems = forgeProblems(parent, name)
  if problems.len > 0:
    return (false, problems[0], "")
  let root = canonicalDir(parent.strip) / name.strip
  let moduleName = moduleNameFor(name.strip)
  var record = ProjectRecord(path: root, name: name.strip, kind: "nim",
    entry: "src/" & moduleName & ".nim", lastOpened: nowEpoch(),
    binDir: defaultBinDir)
  try:
    createDir(root / "src" / moduleName)
    createDir(root / defaultBinDir)
    writeFile(root / defaultBinDir / ".gitkeep", "")
    writeFile(root / ".gitignore", "bin/\n.nimcache/\n")
    writeFile(root / record.entry, renderUisnapTemplate(entrySource, name.strip))
    writeFile(root / "src" / moduleName / "state.nim",
      renderUisnapTemplate(stateSource, name.strip))
    writeFile(root / "src" / moduleName / "views.nim",
      renderUisnapTemplate(viewsSource, name.strip))
    writeFile(root / name.strip & ".nimble", nimbleSource(name.strip))
    writeFile(root / "config.nims", nimConfigSource())
    writeFile(root / "README.md",
      "# " & name.strip & "\n\nEllipse application built with uisnap. " &
      "Open this folder in uisnap to edit the UI in src/" & moduleName &
      "/views.nim.\n\n## Run\n\n    nimble run    # or: nimble hotload\n")
    writeFile(root / manifestFileName, manifestText(record))
  except IOError as err:
    try: removeDir(root)
    except OSError: discard
    return (false, err.msg, "")
  (true, "", root)
