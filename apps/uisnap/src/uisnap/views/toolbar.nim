## project toolbar: sits above the dock (not a dock pane). File and
## Help menus emit semantic events; EditorApp (controller) handles them.

import ellipse/ui/widgets
import ../model/types
import ../controller/runtime

widget Toolbar(m: var EditorModel,
               rt: HotloadRuntime) -> WidgetNode {.Region.}:
  emits SaveRequested()
  emits ShowProjectDialog(tab: int)
  emits DockResetRequested()
  emits HelpDialogRequested(kind: int)
  watches m.version
  var doSave: bool
  let saveLabel = if m.isScratch: "Save project…"
                 elif m.dirty: "Save *"
                 else: "Save"
  var saveBtn = IconButton(widgetId("uisnap/save"), iconSave,
    selected = m.dirty):
    event Pressed:
      doSave = true
  saveBtn = saveBtn.tip(saveLabel)
  var picked = ""
  var fileMenu, helpMenu: WidgetNode
  handleEvents:
    event MenuPicked(e):
      picked = e.label
    fileMenu = MenuTree("uisnap/menu/file", "File", [
      menuItem("New Project…"), menuItem("Open Project…"),
      menuSeparator(), menuItem(saveLabel), menuSeparator(),
      menuItem("Reset Layout")], height = 28'px, icon = iconFile)
    helpMenu = MenuTree("uisnap/menu/help", "Help", [
      menuItem("Keyboard Shortcuts…"),
      menuItem("About UISnap")], height = 28'px, icon = iconCircleHelp)
  if doSave or picked == saveLabel:
    emit SaveRequested()
  elif picked == "New Project…":
    emit ShowProjectDialog(tab: 0)
  elif picked == "Open Project…":
    emit ShowProjectDialog(tab: 1)
  elif picked == "Reset Layout":
    emit DockResetRequested()
  elif picked == "Keyboard Shortcuts…":
    emit HelpDialogRequested(kind: 1)
  elif picked == "About UISnap":
    emit HelpDialogRequested(kind: 2)
  currentUi().gui.build:
    Row(gap = 6'px, padding = (3'px, 6'px), align = AlignCenter):
      insert fileMenu
      insert helpMenu
      insert saveBtn
