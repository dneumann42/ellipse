## project toolbar: sits above the dock (not a dock pane). File and
## Help menus emit semantic events; EditorApp (controller) handles them.
## The View menu (DockViewMenu) acts on the dock directly: presets,
## restoring undocked/closed panes, and NIF layout save/load under
## <projectRoot>/layouts (./layouts for scratch projects).

import std/os
import ellipse/ui/widgets
import ../model/types
import ../controller/runtime

widget Toolbar(m: var EditorModel, st: var EditorUiState,
               rt: HotloadRuntime) -> WidgetNode {.Region.}:
  emits SaveRequested()
  emits ShowProjectDialog(tab: int)
  emits NewWidgetRequested()
  emits EditWidgetRequested()
  emits DockResetRequested()
  emits HelpDialogRequested(kind: int)
  emits ProjectModelsRequested()
  emits ProjectSourceRequested()
  watches m.version, st.playPreview
  var doSave: bool
  let saveLabel = if m.isScratch: "Save project…"
                 elif m.dirty: "Save *"
                 else: "Save"
  var saveBtn = IconButton(widgetId("uisnap/save"), IconSave,
    selected = m.dirty):
    event Pressed:
      doSave = true
  saveBtn = saveBtn.tip(saveLabel)
  let layoutsDir = if m.projectRoot.len > 0: m.projectRoot / "layouts"
                   else: "layouts"
  let viewMenu = DockViewMenu(currentUi(), "uisnap/menu/view", "uisnap-dock",
    layoutsDir = layoutsDir, height = 28'px, icon = IconView)
  var picked = ""
  var fileMenu, helpMenu: WidgetNode
  handleEvents:
    event MenuPicked(e):
      picked = e.label
    fileMenu = MenuTree("uisnap/menu/file", "File", [
      menuItem("New Project…"), menuItem("Open Project…"),
      menuItem("New Widget…"), menuItem("Edit Widget…"),
      menuSeparator(), menuItem(saveLabel), menuSeparator(),
      menuItem("Reset Layout")], height = 28'px, icon = IconFile)
    helpMenu = MenuTree("uisnap/menu/help", "Help", [
      menuItem("Keyboard Shortcuts…"),
      menuItem("About UISnap")], height = 28'px, icon = IconCircleHelp)
  if doSave or picked == saveLabel:
    emit SaveRequested()
  elif picked == "New Project…":
    emit ShowProjectDialog(tab: 0)
  elif picked == "Open Project…":
    emit ShowProjectDialog(tab: 1)
  elif picked == "New Widget…":
    emit NewWidgetRequested()
  elif picked == "Edit Widget…":
    emit EditWidgetRequested()
  elif picked == "Reset Layout":
    emit DockResetRequested()
  elif picked == "Keyboard Shortcuts…":
    emit HelpDialogRequested(kind: 1)
  elif picked == "About UISnap":
    emit HelpDialogRequested(kind: 2)
  var modelsHit, sourceHit, playHit: bool
  let models = Button(widgetId("uisnap/models"), "Models"):
    event Pressed:
      modelsHit = true
  let source = Button(widgetId("uisnap/project-source"), "Project Source"):
    event Pressed:
      sourceHit = true
  let play = Button(widgetId("uisnap/play-preview"),
      if st.playPreview.value: "Design" else: "Run preview",
      selected = st.playPreview.value):
    event Pressed:
      playHit = true
  if modelsHit:
    emit ProjectModelsRequested()
  if sourceHit:
    emit ProjectSourceRequested()
  if playHit:
    st.playPreview := not st.playPreview.value
    st.canvasPressActive = false
  currentUi().gui.build:
    Row(gap = 6'px, padding = 6'px, align = AlignCenter):
      insert fileMenu
      insert viewMenu
      insert helpMenu
      insert saveBtn
      insert models
      insert source
      insert play
