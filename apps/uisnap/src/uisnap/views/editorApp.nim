## EditorApp: the controller widget. Owns no document logic of
## its own: child pane widgets emit semantic events, the handlers
## below record intents, and the body routes them to model ops
## (model/editing.nim) and project sessions
## (controller/projectSession.nim) after the tree is built.
## Layout: toolbar above the dock; the left dock pane is a split
## view (finder over tree, draggable divider), the right dock pane
## holds only the inspector, problems below, canvas center.

import std/os
import ellipse/ui/widgets
import ellipse/fileDialogs
import ellipse/streaming/client
import ellipse/streaming/protocol
import ../model/types
import ../model/editor
import ../model/editing
import ../model/selection
import ../model/[modelForm, projectSource, widgetForm]
import ../model/inspector
import ../model/previewHarness
import ../controller/runtime
import ../controller/[projectSession, inspectorEdits]
import ./[toolbar, finder, canvasPane, inspectorPane, problems,
    projectDialog, helpDialog, widgetTree, widgetDialog, widgetFormDialog, projectWorkspace]

widget EditorApp(m: var EditorModel, st: var EditorUiState,
                 rt: var HotloadRuntime, artist: Artist2D) -> WidgetNode {.Region.}:
  watches m.version, m.selectedTop, m.selectedCall, m.selectedPath, m.path,
    st.inspTab, st.callSource, st.defSource, st.gallerySearch, st.showNewForm,
    st.newName, st.newParent, st.projDialogTab, st.pickSeq, st.dragSeq, st.propName, st.propValue, st.eventName,
    st.eventBody, st.rawText, st.helpKind, st.showWidgetForm, st.newWidgetName,
    st.widgetFormRev, st.widgetFormTab
  if theme != darkWidgets():
    theme = darkWidgets()
  ## dock pane bodies are closures stored in DockState; capture the
  ## plugin-owned state by pointer so they stay valid across frames
  let mp = addr m
  let sp = addr st
  let rp = addr rt
  var saveHit, saveProjectHit, resetHit, createHit, openHit: bool
  var widgetCreateName: string
  var newWidgetHit, editWidgetHit, widgetCreateHit, widgetSaveHit: bool
  var modelsHit, sourceHit: bool
  var showProjTab = -1
  var helpKindHit = 0
  var finderDropCancelled, childSelected: bool
  var browseNewHit, browseOpenHit, browseSaveHit: bool
  var finderDroppedName, finderEditName: string
  var treeSelectPath: seq[int]
  var treeSelectHit: bool
  var reorderParent, moveSource, moveTarget: seq[int]
  var reorderFrom, reorderTo: int
  var reorderHit: bool
  var finderDropPath: seq[int]
  var canvasClick: bool
  var canvasClickX, canvasClickY: float32
  var rootSelection: string
  var childSelPath, childMovePath, childDelPath: seq[int]
  var childMoveDir: int
  var closedId, undockedId, dockedId: string
  var dockedZone = dzCenter
  var rootNode: WidgetNode
  var ui = currentUi()
  if st.drag.active:
    discard input.held
    updateFinderDrag(m, st, ui)
  handleEvents:
    event ProjectModelsRequested:
      modelsHit = true
    event ProjectSourceRequested:
      sourceHit = true
    event SaveRequested:
      saveHit = true
    event ShowProjectDialog(e):
      showProjTab = e.tab
    event HelpDialogRequested(e):
      helpKindHit = e.kind
    event NewWidgetRequested:
      newWidgetHit = true
    event EditWidgetRequested:
      editWidgetHit = true
    event WidgetFormCreateRequested:
      widgetCreateHit = true
    event WidgetSaveRequested:
      widgetSaveHit = true
    event DockResetRequested:
      resetHit = true
    event FinderEditRequested(e):
      finderEditName = e.name
    event WidgetTreeSelectRequested(e):
      treeSelectPath = e.path
      treeSelectHit = true
    event WidgetTreeReorderRequested(e):
      reorderParent = e.parentPath
      reorderFrom = e.fromIndex
      reorderTo = e.toIndex
      reorderHit = true
    event WidgetTreeMoveRequested(e):
      moveSource = e.source
      moveTarget = e.target
    event CanvasClickedAt(e):
      canvasClick = true
      canvasClickX = e.x
      canvasClickY = e.y
    event RootSelectRequested(e):
      rootSelection = e.name
    event ChildSelectRequested(e):
      childSelected = true
      childSelPath = e.path
    event ChildMoveRequested(e):
      childMovePath = e.path
      childMoveDir = e.dir
    event ChildDeleteRequested(e):
      childDelPath = e.path
    event CreateProjectRequested:
      createHit = true
    event WidgetCreateRequested(e):
      widgetCreateName = e.name
      widgetCreateHit = true
    event OpenProjectRequested:
      openHit = true
    event SaveProjectRequested:
      saveProjectHit = true
    event BrowseNewParentRequested:
      browseNewHit = true
    event BrowseOpenRequested:
      browseOpenHit = true
    event BrowseSaveParentRequested:
      browseSaveHit = true
    event DockPaneClosed(e):
      closedId = e.id
    event DockPaneUndocked(e):
      undockedId = e.id
    event DockPaneDocked(e):
      dockedId = e.id
      dockedZone = e.zone
    let dockNode = Dock("uisnap-dock"):
      left "gallery", "Widgets", 256'px:
        SplitView("uisnap/left-split", WidgetFinder(mp[], sp[]),
          WidgetTree(mp[], sp[]), sp[].leftSplitPx, sp[].leftSplitDrag)
      right "inspector", "Inspector", 320'px:
        Inspector(mp[], sp[])
      bottom "problems", "Problems", 146'px:
        ProblemsPane(mp[], rp[])
      center "canvas", "Canvas":
        CanvasPane(mp[], sp[], rp[], artist)
    rootNode = currentUi().gui.build:
      Column(gap = 6'px, padding = 8'px, grow = 1,
             limits = SizeLimits(min: px(0))):
        Toolbar(m, st, rt)
        insert dockNode
    discard ProjectDialog(m, st)
    discard HelpDialog(st)
    discard ProjectModelsDialog(m, st)
    discard ProjectSourceDialog(m, st)
    if st.widgetFormRev.value > 0:
      discard WidgetFormDialog(m, st)
    else:
      discard CreateWidgetDialog(m, st)
  let dragOrigin = vec2(st.drag.fromX, st.drag.fromY)
  let dragPoint = vec2(st.drag.x, st.drag.y)
  ui.drawDragPreview("uisnap/finder-drag", st.dragPreview, st.drag.name,
    dragOrigin, dragPoint, st.drag.active and dragMoved(dragOrigin, dragPoint))
  ## Route recorded intents to the model after the tree is built.
  case st.dragDropKind
  of dragDropped:
    finderDroppedName = st.dragDropName
    finderDropPath = st.dragDropPath
  of dragCancelled:
    finderDropCancelled = true
  of dragNone:
    discard
  st.dragDropKind = dragNone
  # Finish the current field edits before an action changes their target
  # or saves the project.
  if modelsHit or sourceHit or widgetCreateHit or widgetSaveHit or
      newWidgetHit or editWidgetHit or
      showProjTab >= 0 or saveHit or saveProjectHit or createHit or openHit or widgetCreateName.len > 0 or
      (st.pickedPath.len > 0 and st.pickFor == fptOpenProject) or
      finderDroppedName.len > 0 or
      finderEditName.len > 0 or rootSelection.len > 0 or childSelected or treeSelectHit or reorderHit or
      moveSource.len > 0 or childMovePath.len > 0 or childDelPath.len > 0:
    flushInspectorEdits(m, st)
  if saveHit:
    if m.isScratch:
      st.savePath := getCurrentDir() / m.projectName
      st.savingProject := true
      st.showNewForm := true
    else:
      saveCurrent(m)
  if showProjTab >= 0:
    st.projDialogTab := showProjTab
    st.savingProject := false
    st.showNewForm := true
  if helpKindHit != 0:
    st.helpKind := helpKindHit
  if modelsHit:
    openModels(m, st)
  if sourceHit:
    openProjectSource(m, st)
  if newWidgetHit:
    openNewWidgetForm(m, st)
  if editWidgetHit:
    discard openEditWidgetForm(m, st)
  if widgetCreateHit and createWidgetFromForm(m, st):
    st.showWidgetForm := false
  if widgetSaveHit and saveWidgetForm(m, st):
    st.showWidgetForm := false
  if resetHit:
    resetDock(currentUi(), "uisnap-dock")
  if finderDroppedName.len > 0:
    if finderDropPath.len > 0:
      insertOntoTreeRow(m, st, finderDroppedName, finderDropPath)
    else:
      insertChild(m, st, finderDroppedName)
  if finderDropCancelled:
    m.status = "drop cancelled (outside canvas and tree)"
    bump(m)
  if finderEditName.len > 0:
    setPreviewWidget(m, finderEditName)
    st.defName = finderEditName
    st.inspTab := 3
    loadCallFields(m, st)
  if canvasClick:
    if rt.session != nil and rt.session.connected:
      rt.session.sendEditorCmd(EditorCmdMsg(kind: ecSelectAt,
        x: canvasClickX, y: canvasClickY))
  if rootSelection.len > 0:
    selectRoot(m, st, rootSelection)
  if treeSelectHit:
    selectPath(m, st, treeSelectPath)
  if reorderHit:
    moveChildTo(m, st, reorderParent, reorderFrom, reorderTo)
  if moveSource.len > 0:
    moveOntoTreeRow(m, st, moveSource, moveTarget)
  if childSelected:
    selectPath(m, st, childSelPath)
  if childMovePath.len > 0:
    selectPath(m, st, childMovePath)
    moveSelected(m, st, childMoveDir)
  if childDelPath.len > 0:
    selectPath(m, st, childDelPath)
    deleteSelected(m, st)
  if st.pickedPath.len > 0:
    ## native folder picker result, drained by runtime poll
    let picked = st.pickedPath
    st.pickedPath = ""
    case st.pickFor
    of fptNewParent:
      st.newParent := picked
    of fptOpenProject:
      st.newParent := picked
      if not (m.isScratch and m.dirty) and openProject(m, st, rt, picked):
        st.showNewForm := false
    of fptSaveParent:
      st.savePath := picked / m.projectName
    of fptNone:
      discard
    st.pickFor = fptNone
  if browseNewHit or browseOpenHit or browseSaveHit:
    st.pickFor = if browseNewHit: fptNewParent
                 elif browseSaveHit: fptSaveParent
                 else: fptOpenProject
    let loc = if browseSaveHit: st.savePath.value.parentDir
              else: st.newParent.value
    try:
      discard openFolderDialog(rt.window, if loc.len > 0: loc else: getHomeDir())
    except SDLError as err:
      st.pickFor = fptNone
      m.status = "folder picker unavailable: " & err.msg
      bump(m)
  if createHit:
    createProject(m, st, rt)
  if widgetCreateName.len > 0:
    let werr = createWidgetDef(m, st, widgetCreateName)
    if werr.len == 0:
      st.showWidgetForm := false
    else:
      m.status = werr
      bump(m)
  if openHit:
    if openProject(m, st, rt, st.newParent.value):
      st.showNewForm := false
  if saveProjectHit:
    discard saveScratchProject(m, st, rt, st.savePath.value)
  if closedId.len > 0:
    m.status = "pane closed: " & closedId
    bump(m)
  if undockedId.len > 0:
    m.status = "pane undocked: " & undockedId
    bump(m)
  if dockedId.len > 0:
    m.status = "pane docked: " & dockedId & " (" & $dockedZone & ")"
    bump(m)
  syncPreview(rt, m)
  rootNode
