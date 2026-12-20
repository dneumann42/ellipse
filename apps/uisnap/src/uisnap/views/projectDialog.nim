## new/open project dialog: a Modal with New/Open tabs, live
## validation (forge problems / detectProject), and Browse...
## buttons that ask the controller to open the native folder
## picker (results land back in the bound fields).

import std/[os, strutils]
import ellipse/ui/widgets
import ../model/types
import ../model/project

widget ProjectDialog(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  emits CreateProjectRequested()
  emits OpenProjectRequested()
  emits BrowseNewParentRequested()
  emits BrowseOpenRequested()
  emits SaveProjectRequested()
  emits BrowseSaveParentRequested()
  watches m.version, st.showNewForm, st.projDialogTab, st.newName, st.newParent,
    st.savingProject, st.savePath
  let openNow = st.showNewForm.value
  let tab = st.projDialogTab.value
  let saving = st.savingProject.value
  let willDiscard = m.isScratch and m.dirty
  let focusId = widgetId(if saving: "uisnap/savepath"
                         elif tab == 0: "uisnap/newname"
                         else: "uisnap/openpath")
  if openNow and (not st.projDialogWasOpen or
      tab != st.projDialogLastTab):
    setFocus(focusId)
  st.projDialogWasOpen = openNow
  st.projDialogLastTab = tab
  if openNow:
    st.projDialogShown = true
  if not st.projDialogShown:
    return WidgetNode()
  ## watched value cleared, exit fade still running: keep rendering
  ## the dialog with closing = true until Modal reports DialogClosed
  let closing = not openNow
  var body, footer: seq[WidgetNode]
  var createHit, openHit, cancelHit, saveHit: bool
  var browseNewHit, browseOpenHit, browseSaveHit: bool
  var dismissReason = ""
  var gone = false
  if not saving:
    let tabs = st.projDialogTab.bound(v):
      TabStrip("uisnap/projtab", ["New project", "Open project"], v)
    body.add tabs
    if willDiscard:
      body.add Label("Switching projects will discard this scratch project's changes.",
        size = 13, muted = true, height = 20)
  if saving:
    let pathF = st.savePath.bound(v):
      TextField(widgetId("uisnap/savepath"), v, "new project folder", width = 240)
    let browseBtn = Button(widgetId("uisnap/browse-saveparent"), "Browse…"):
      event Pressed:
        browseSaveHit = true
    let folderRow = currentUi().gui.build:
      Row(gap = 6'px):
        insert pathF.withSizing(grow = 1, shrink = 1,
          limits = SizeLimits(min: px(0)))
        insert browseBtn
    body.add Labeled("New project folder", folderRow)
    if m.status.startsWith("save failed:"):
      body.add Label(m.status, size = 13, muted = true, height = 20)
  elif tab == 0:
    let nameF = st.newName.bound(v):
      TextField(widgetId("uisnap/newname"), v, "project-name", width = 240)
    let parentF = st.newParent.bound(v):
      TextField(widgetId("uisnap/newparent"), v, "parent folder", width = 240)
    let browseBtn = Button(widgetId("uisnap/browse-newparent"), "Browse..."):
      event Pressed:
        browseNewHit = true
    let nameRow = currentUi().gui.build:
      Row(gap = 0'px):
        insert nameF.withSizing(grow = 1, shrink = 1,
          limits = SizeLimits(min: px(0)))
    body.add Labeled("Project name", nameRow)
    let parentRow = currentUi().gui.build:
      Row(gap = 6'px):
        insert parentF.withSizing(grow = 1, shrink = 1,
          limits = SizeLimits(min: px(0)))
        insert browseBtn
    body.add Labeled("Parent folder (optional)", parentRow)
    let name = st.newName.value.strip()
    let parent = st.newParent.value.strip()
    if name.len > 0 and parent.len > 0:
      body.add Label("Will create: " & parent / name,
        size = 13, muted = true, height = 20)
      for problem in forgeProblems(parent, name):
        body.add Label(problem, size = 13, muted = true, height = 20)
    elif parent.len == 0:
      body.add Label("Leave the folder blank to work in memory.",
        size = 13, muted = true, height = 20)
  else:
    let pathF = st.newParent.bound(v):
      TextField(widgetId("uisnap/openpath"), v, "project folder", width = 240)
    let browseBtn = Button(widgetId("uisnap/browse-open"), "Browse..."):
      event Pressed:
        browseOpenHit = true
    let folderRow = currentUi().gui.build:
      Row(gap = 6'px):
        insert pathF.withSizing(grow = 1, shrink = 1,
          limits = SizeLimits(min: px(0)))
        insert browseBtn
    body.add Labeled("Project folder", folderRow)
    let path = st.newParent.value.strip()
    if path.len > 0:
      let (ok, record, err) = detectProject(path)
      body.add Label(if ok: "Project: " & record.name & "  (" & record.entry & ")"
                     else: "Not a uisnap project: " & err,
        size = 13, muted = true, height = 20)
    else:
      body.add Label("Choose the folder containing the project's ellipse.nif manifest.",
        size = 13, muted = true, height = 20)
  let cancelBtn = Button(widgetId("uisnap/projcancel"), "Cancel"):
    event Pressed:
      cancelHit = true
  footer.add cancelBtn
  if saving:
    let saveBtn = Button(widgetId("uisnap/saveproj"), "Save project",
      selected = true):
      event Pressed:
        saveHit = true
    footer.add saveBtn
  elif tab == 0:
    let createBtn = Button(widgetId("uisnap/createproj"),
      if willDiscard: "Discard & create" else: "Create project",
      selected = true):
      event Pressed:
        createHit = true
    footer.add createBtn
  else:
    let openBtn = Button(widgetId("uisnap/openproj"),
      if willDiscard: "Discard & open" else: "Open project",
      selected = true):
      event Pressed:
        openHit = true
    footer.add openBtn
  let enterHit = input.hasKey(Enter) and focused(focusId)
  handleEvents:
    event DialogDismissed(e):
      dismissReason = e.reason
    event DialogClosed:
      gone = true
    discard Modal("uisnap/project-dialog",
      if saving: "Save project" elif tab == 0: "New project" else: "Open project",
      body, footer,
      width = 560'f32,
      header = DialogHeader(enabled: true, draggable: true,
        closeButton: true),
      closing = closing)
  if gone:
    st.projDialogShown = false
  elif closing:
    discard
  else:
    if browseNewHit:
      emit BrowseNewParentRequested()
    if browseOpenHit:
      emit BrowseOpenRequested()
    if browseSaveHit:
      emit BrowseSaveParentRequested()
    if saveHit or (enterHit and saving):
      emit SaveProjectRequested()
    elif createHit or (enterHit and tab == 0 and not willDiscard):
      emit CreateProjectRequested()
    elif openHit or (enterHit and tab == 1 and not willDiscard):
      emit OpenProjectRequested()
    elif cancelHit or dismissReason.len > 0:
      st.showNewForm := false
  WidgetNode()
