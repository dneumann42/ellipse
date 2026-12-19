## new/open project dialog: a Modal with New/Open tabs, live
## validation (forge problems / detectProject), and Browse...
## buttons that ask the controller to open the native folder
## picker (results land back in the bound fields).

import std/[os, strutils]
import ellipse/ui/widgets
import ../model/types
import ../model/project

widget ProjectDialog(st: var EditorUiState) -> WidgetNode {.Region.}:
  emits CreateProjectRequested()
  emits OpenProjectRequested()
  emits BrowseNewParentRequested()
  emits BrowseOpenRequested()
  watches st.showNewForm, st.projDialogTab, st.newName, st.newParent
  let openNow = st.showNewForm.value
  let tab = st.projDialogTab.value
  let focusId = widgetId(if tab == 0: "uisnap/newname"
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
  var createHit, openHit, cancelHit: bool
  var browseNewHit, browseOpenHit: bool
  var dismissReason = ""
  var gone = false
  let tabs = st.projDialogTab.bound(v):
    TabStrip("uisnap/projtab", ["New project", "Open project"], v)
  body.add tabs
  if tab == 0:
    let nameF = st.newName.bound(v):
      TextField(widgetId("uisnap/newname"), v, "project-name", width = 240)
    let parentF = st.newParent.bound(v):
      TextField(widgetId("uisnap/newparent"), v, "parent folder", width = 240)
    let browseBtn = Button(widgetId("uisnap/browse-newparent"), "Browse..."):
      event Pressed:
        browseNewHit = true
    body.add Labeled("Project name",
      row([nameF.withSizing(grow = 1, shrink = 1,
        limits = SizeLimits(min: px(0)))], gap = 0'px))
    body.add Labeled("Parent folder",
      row([parentF.withSizing(grow = 1, shrink = 1,
        limits = SizeLimits(min: px(0))), browseBtn], gap = 6'px))
    let name = st.newName.value.strip()
    let parent = st.newParent.value.strip()
    if name.len > 0 and parent.len > 0:
      body.add Label("Will create: " & parent / name,
        size = 13, muted = true, height = 20)
      for problem in forgeProblems(parent, name):
        body.add Label(problem, size = 13, muted = true, height = 20)
    else:
      body.add Label("Name the project and choose where it will be created.",
        size = 13, muted = true, height = 20)
  else:
    let pathF = st.newParent.bound(v):
      TextField(widgetId("uisnap/openpath"), v, "project folder", width = 240)
    let browseBtn = Button(widgetId("uisnap/browse-open"), "Browse..."):
      event Pressed:
        browseOpenHit = true
    body.add Labeled("Project folder",
      row([pathF.withSizing(grow = 1, shrink = 1,
        limits = SizeLimits(min: px(0))), browseBtn], gap = 6'px))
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
  if tab == 0:
    let createBtn = Button(widgetId("uisnap/createproj"), "Create project",
      selected = true):
      event Pressed:
        createHit = true
    footer.add createBtn
  else:
    let openBtn = Button(widgetId("uisnap/openproj"), "Open project",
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
      if tab == 0: "New project" else: "Open project", body, footer,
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
    if createHit or (enterHit and tab == 0):
      emit CreateProjectRequested()
    elif openHit or (enterHit and tab == 1):
      emit OpenProjectRequested()
    elif cancelHit or dismissReason.len > 0:
      st.showNewForm := false
  WidgetNode()
