## uisnap entry point: CLI parsing + plugin wiring only. All
## editor behaviour lives in model/ (document ops), controller/
## (runtime + project sessions) and views/ (widgets; EditorApp is
## the controller widget).

import std/os
import ellipse/applications
import ellipse/ui/widgets
import ellipse/streaming/serverPlugin
import ./uisnap/model/[types, editor]
import ./uisnap/controller/[uiState, runtime, projectSession, inspectorEdits]
import ./uisnap/views/editorApp

proc defaultPreviewPath(): string =
  ## prebuilt scratch app served on the canvas instantly while the
  ## opened project builds (nimble app builds it beside the exe;
  ## UISNAP_DEFAULT_PREVIEW overrides for tests/dev)
  let env = getEnv("UISNAP_DEFAULT_PREVIEW")
  if env.len > 0 and fileExists(env):
    return env
  let beside = parentDir(getAppFilename()) / "uisnap-default-preview"
  if fileExists(beside) and hasCurrentStreamVersion(beside): beside else: ""

plugin Uisnap:
  var model = initEditorModel()
  var uiState = initEditorUiState()
  var runtime = HotloadRuntime()

  proc load(app: var Application; model: var EditorModel;
            uiState: var EditorUiState; runtime: var HotloadRuntime) =
    discard app.setWindowTitle("uisnap - Nim UI editor")
    runtime.window = app.window
    runtime.defaultPreview = defaultPreviewPath()
    var projectDir = ""
    var newName = ""
    var newParent = ""
    var i = 1
    while i <= paramCount():
      case paramStr(i)
      of "--project":
        if i < paramCount():
          projectDir = paramStr(i + 1)
          inc i
      of "--new":
        if i < paramCount():
          newName = paramStr(i + 1)
          inc i
      of "--parent":
        if i < paramCount():
          newParent = paramStr(i + 1)
          inc i
      else:
        discard
      inc i
    if projectDir.len > 0:
      discard openProject(model, uiState, runtime, projectDir)
    elif newName.len > 0:
      uiState.newName := newName
      if newParent.len > 0:
        uiState.newParent := newParent
      createProject(model, uiState, runtime)
    else:
      openScratchProject(model, uiState, runtime)
    if not overlayHelperFound():
      model.status &= "  ellipse-overlay helper not found next to the " &
        "executable - pane undock unavailable (nimble run builds it)"
      bump(model)
    if runtime.defaultPreview.len == 0:
      model.status &= "  uisnap-default-preview not found - canvas " &
        "waits for the first build (nimble app builds it)"
      bump(model)

  proc unload(model: var EditorModel; uiState: var EditorUiState;
              runtime: var HotloadRuntime) =
    if model.projectRoot.len > 0:
      flushInspectorEdits(model, uiState)
    stopRuntime(runtime)

  proc update(ui: var WidgetUi, artist: Artist2D,
              model: var EditorModel, uiState: var EditorUiState,
              runtime: var HotloadRuntime) {.order: -90.} =
    pollRuntime(runtime, model, uiState, ui, artist)

  proc buildUi(ui: var WidgetUi, root: var WidgetNode, model: var EditorModel,
               uiState: var EditorUiState, runtime: var HotloadRuntime,
               artist: Artist2D) =
    root = ui.build:
      EditorApp(model, uiState, runtime, artist)

when isMainModule:
  startApplication(ApplicationConfig(applicationId: "uisnap",
    title: "uisnap - Nim UI editor", size: vec2(1280, 720)))
