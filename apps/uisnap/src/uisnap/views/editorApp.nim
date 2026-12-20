## EditorApp: the controller widget. Owns no document logic of
## its own: child pane widgets emit semantic events, the handlers
## below record intents, and the body routes them to model ops
## (model/editing.nim) and project sessions
## (controller/projectSession.nim) after the tree is built.
## Layout: toolbar above the dock; the dock holds
## finder/inspector/problems/canvas.

import std/os
import ellipse/ui/widgets
import ellipse/fileDialogs
import ellipse/streaming/client
import ellipse/streaming/protocol
import ../model/types
import ../model/editor
import ../model/editing
import ../model/selection
import ../model/inspector
import ../controller/runtime
import ../controller/[projectSession, inspectorEdits]
import ./[toolbar, finder, canvasPane, inspectorPane, problems,
  projectDialog, helpDialog, widgetTree]

widget EditorApp(m: var EditorModel, st: var EditorUiState,
                 rt: var HotloadRuntime, artist: Artist2D) -> WidgetNode {.Region.}:
  watches m.version, m.selectedTop, m.selectedCall, m.selectedPath, m.path,
    st.inspTab, st.callSource, st.defSource, st.gallerySearch, st.showNewForm,
    st.newName, st.newParent, st.projDialogTab, st.pickSeq, st.dragSeq, st.propName, st.propValue, st.eventName,
    st.eventBody, st.rawText, st.helpKind
  if theme != darkWidgets():
    theme = darkWidgets()
  ## dock pane bodies are closures stored in DockState; capture the
  ## plugin-owned state by pointer so they stay valid across frames
  let mp = addr m
  let sp = addr st
  let rp = addr rt
  var saveHit, saveProjectHit, resetHit, createHit, openHit: bool
  var showProjTab = -1
  var helpKindHit = 0
  var finderDropCancelled, childSelected: bool
  var browseNewHit, browseOpenHit, browseSaveHit: bool
  var finderDroppedName, finderEditName: string
  var treeSelectPath: seq[int]
  var treeSelectHit: bool
  var reorderParent: seq[int]
  var reorderFrom, reorderTo: int
  var reorderHit: bool
  var finderDropX, finderDropY: float32
  var canvasClick: bool
  var canvasClickX, canvasClickY: float32
  var rootSelection: string
  var childSelPath, childMovePath, childDelPath: seq[int]
  var childMoveDir: int
  var closedId, undockedId, dockedId: string
  var dockedZone = dzCenter
  var rootNode: WidgetNode
  handleEvents:
    event SaveRequested:
      saveHit = true
    event ShowProjectDialog(e):
      showProjTab = e.tab
    event HelpDialogRequested(e):
      helpKindHit = e.kind
    event DockResetRequested:
      resetHit = true
    event FinderDropped(e):
      finderDroppedName = e.name
      finderDropX = e.x
      finderDropY = e.y
    event FinderDropCancelled(e):
      finderDropCancelled = true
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
        WidgetFinder(mp[], sp[])
      right "inspector", "Inspector", 320'px:
        Inspector(mp[], sp[])
      right "tree", "Tree", 280'px:
        WidgetTree(mp[], sp[])
      bottom "problems", "Problems", 146'px:
        ProblemsPane(mp[], rp[])
      center "canvas", "Canvas":
        CanvasPane(mp[], sp[], rp[], artist)
    rootNode = currentUi().gui.build:
      Column(gap = 0'px, grow = 1, limits = SizeLimits(min: px(0))):
        Toolbar(m, rt)
        insert dockNode
    discard ProjectDialog(m, st)
    discard HelpDialog(st)
  ## route recorded intents to the model, after the tree is built
  if st.dragDropKind != dragNone:
    ## drop finalized by runtime poll (FinderItem missed the release)
    case st.dragDropKind
    of dragDropped:
      finderDroppedName = st.dragDropName
      finderDropX = st.dragDropX
      finderDropY = st.dragDropY
    of dragCancelled, dragNone:
      finderDropCancelled = true
    st.dragDropKind = dragNone
  # Finish the current field edits before an action changes their target
  # or saves the project.
  if showProjTab >= 0 or saveHit or saveProjectHit or createHit or openHit or
      (st.pickedPath.len > 0 and st.pickFor == fptOpenProject) or
      finderDroppedName.len > 0 or
      finderEditName.len > 0 or rootSelection.len > 0 or childSelected or treeSelectHit or reorderHit or
      childMovePath.len > 0 or childDelPath.len > 0:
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
  if resetHit:
    resetDock(currentUi(), "uisnap-dock")
  if finderDroppedName.len > 0:
    ## a tree row drop wins over the canvas (the panes never overlap)
    let treeTarget = treeRowPathAt(m, currentUi(),
      vec2(finderDropX, finderDropY))
    let b = widgetBounds(widgetId(canvasKey))
    if treeTarget.len > 0:
      insertOntoTreeRow(m, st, finderDroppedName, treeTarget)
    elif b.isSome and b.get.contains(vec2(finderDropX, finderDropY)):
      insertChild(m, st, finderDroppedName)
    else:
      m.status = "drop cancelled (outside canvas)"
      bump(m)
  if finderDropCancelled:
    m.status = "drop cancelled (outside canvas)"
    bump(m)
  if finderEditName.len > 0:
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
  syncScratchPreview(rt, m)
  rootNode
