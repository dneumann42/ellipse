## canvas runtime: in-process hotload supervisor + dumb-client
## session for the project being edited. Polled once per frame from
## the plugin update hook; selection messages from the canvas are
## applied to the model here.

import std/[monotimes, options, os, strutils, times]
import sdl3
import ellipse/fileDialogs
import ellipse/ui/widgets
import ellipse/streaming/hotload
import ellipse/streaming/client
import ellipse/streaming/protocol
import ellipse/streaming/remoteView
import ellipse/overlays/host
import ellipse/uisnap/uisnap
import ../model/[types, lookup, catalog, selection, previewHarness]

import ./inspectorEdits
import ../views/widgetTree

export hotload, protocol

const canvasKey* = "uisnap-canvas"

proc overlayHelperFound*(): bool =
  ## single source of truth: overlays/host.findOverlayHelper
  let helper = findOverlayHelper()
  helper.len > 0 and fileExists(helper)

type
  HotloadRuntime* = object
    window*: Window ## parent window for native folder pickers
    supervisor*: HotloadSupervisor
    session*: RemoteSession
    socketPath*: string
    lastFrameSeq*: uint32
    lastEditorSeq*: uint32
    lastReconnectTicks*: int64
    sessionGeneration: int
    mapDirty*: bool
    previewRoot*: string
    previewBuild*: string
    defaultPreview*: string ## prebuilt app shown instantly while a project builds
    skipBuild*: bool ## serve defaultPreview as-is (widget-test binary cache)

proc collectMap(m: EditorModel; el: UiElem; path: seq[int];
                dest: var seq[EditorMapEntry]) =
  if el.kind != ueCall:
    return
  let id = explicitIdOf(el)
  if id.len > 0:
    dest.add EditorMapEntry(path: path, widgetId: id, name: el.callName,
      isContainer: isContainerName(m, el.callName))
  for i, ch in el.children:
    collectMap(m, ch, path & i, dest)

proc stopRuntime*(rt: var HotloadRuntime) =
  if rt.supervisor != nil:
    rt.supervisor.stop()
    rt.supervisor = nil
  if rt.session != nil:
    try: rt.session.close()
    except CatchableError: discard
    rt.session = nil
    registerRemoteSession(widgetId(canvasKey), nil)
  for dir in [rt.previewRoot, rt.previewBuild]:
    if dir.len > 0:
      try: removeDir(dir)
      except OSError as err:
        stderr.writeLine("uisnap: could not remove preview: " & err.msg)
  rt.previewRoot = ""
  rt.previewBuild = ""
  rt.socketPath = ""
  rt.lastReconnectTicks = 0
  rt.sessionGeneration = 0
  rt.mapDirty = false
  rt.lastEditorSeq = 0
  rt.lastFrameSeq = 0

proc startRuntime*(rt: var HotloadRuntime; root, entryRel: string) =
  let sup = newHotloadSupervisor(root, entryRel,
    root / "bin" / ".hotload.sock", "1280x720@1")
  sup.keepServerOnFailure = true
  sup.editorPreview = true
  if rt.previewBuild.len > 0:
    sup.binaryPath = rt.previewBuild / extractFilename(sup.binaryPath)
    sup.nextBinaryPath = sup.binaryPath & ".next"
    sup.serverDataDir = rt.previewRoot / "bin" / "appdata"
  if rt.defaultPreview.len > 0 and fileExists(rt.defaultPreview):
    sup.initialBinary = rt.defaultPreview
    sup.reuseBinary = rt.skipBuild
  rt.supervisor = sup
  rt.socketPath = sup.socketPath
  sup.start()

proc previewRelPath*(m: EditorModel; path: string): string =
  ## model file path relative to the project root (preview copy
  ## layout); scratch files are already relative
  if path.isAbsolute and m.projectRoot.len > 0 and
      path.startsWith(m.projectRoot):
    result = relativePath(path, m.projectRoot)
  else:
    result = path

proc syncPreview*(rt: HotloadRuntime; m: var EditorModel) =
  ## mirror the model files into the preview copy and point its
  ## entry at the canvas widget (see model/previewHarness); the
  ## hotload watcher rebuilds when a written file changes
  if rt.previewRoot.len == 0 or not m.previewDirty:
    return
  m.previewDirty = false
  try:
    for file in m.files:
      let path = rt.previewRoot / previewRelPath(m, file.path)
      let source = renderDoc(file.doc)
      createDir(path.parentDir)
      if not fileExists(path) or readFile(path) != source:
        writeFile(path, source)
    let target = m.previewWidget.value
    if target.len > 0 and target != "RootView":
      let (viewsPath, viewsText, werr) = harnessWidgetSource(m, target)
      var entryText = ""
      var eerr = werr
      if eerr.len == 0:
        let entryPath = rt.previewRoot / m.projectEntry
        if fileExists(entryPath):
          let (htext, herr) =
            harnessEntrySource(readFile(entryPath), target)
          if herr.len > 0:
            eerr = herr
          else:
            entryText = htext
        else:
          eerr = "entry file missing in preview copy"
      if eerr.len > 0:
        m.status = "canvas widget switch failed: " & eerr
        bump(m)
      else:
        let vp = rt.previewRoot / previewRelPath(m, viewsPath)
        if not fileExists(vp) or readFile(vp) != viewsText:
          createDir(vp.parentDir)
          writeFile(vp, viewsText)
        let ep = rt.previewRoot / m.projectEntry
        if readFile(ep) != entryText:
          writeFile(ep, entryText)
  except CatchableError as err:
    m.status = "preview update failed: " & err.msg
    bump(m)

proc syncScratchPreview*(rt: HotloadRuntime; m: var EditorModel) =
  ## old name kept for callers outside the runtime poll loop
  syncPreview(rt, m)

proc sendMapAndSelection*(rt: HotloadRuntime; m: EditorModel) =
  if rt.session == nil or not rt.session.connected:
    return
  let (okw, w) = selectedWidget(m)
  var entries: seq[EditorMapEntry]
  if okw:
    for i, el in w.body:
      collectMap(m, el, @[i], entries)
  rt.session.sendEditorCmd(EditorCmdMsg(kind: ecSetMap, map: entries))
  rt.session.sendEditorCmd(EditorCmdMsg(kind: ecSetSelection,
    path: m.selectedPath.value))

proc updateFinderDrag*(m: EditorModel; ui: var EditorUiState; widgetUi: var WidgetUi) =
  ## The editor and runtime share one release path, even if the finder
  ## region was skipped. The release edge can be the only motion event.
  if not ui.drag.active: return
  let input = widgetUi.inputSnapshot()
  let previous = vec2(ui.drag.x, ui.drag.y)
  if input.held and input.pointerReleased.isNone:
    if input.pointer != previous:
      ui.drag.x = input.pointer.x
      ui.drag.y = input.pointer.y
      ui.dragSeq := ui.dragSeq.value + 1
    return

  let point = input.pointerReleased.get(previous)
  ui.dragDropPath.setLen(0)
  ui.dragDropKind = dragNone
  if dragMoved(vec2(ui.drag.fromX, ui.drag.fromY), point):
    ui.dragDropPath = treeRowPathAt(m, widgetUi, point)
    ui.dragDropKind = if ui.dragDropPath.len > 0 or
        widgetUi.hitsDropTarget(widgetId(canvasKey), point): dragDropped
      else: dragCancelled
  ui.dragDropName = ui.drag.name
  ui.drag = DragState()
  ui.dragJustEnded = true
  ui.dragSeq := ui.dragSeq.value + 1

proc pollRuntime*(rt: var HotloadRuntime; m: var EditorModel;
                  ui: var EditorUiState; widgetUi: var WidgetUi;
                  artist: Artist2D) =
  ## drive hotload supervisor + dumb client session (playground
  ## hotload pattern, in-process). Called from plugin update.
  while true:
    ## drain native folder-picker results first: picking must work
    ## even before any project runtime is running
    let picked = takeFileDialogResult()
    if picked.isNone:
      break
    if picked.get.outcome == fdPicked and picked.get.paths.len > 0:
      ui.pickedPath = picked.get.paths[0]
      ## plain-field writes don't dirty regions: bump a watched
      ## counter so EditorApp reruns and processes the pick
      ui.pickSeq := ui.pickSeq.value + 1
    elif picked.get.outcome == fdFailed:
      m.status = "folder dialog failed: " & picked.get.message
      bump(m)
  if ui.drag.active and not widgetUi.pointerHeld():
    updateFinderDrag(m, ui, widgetUi)
  pollInspectorEdits(m, ui, widgetUi.gui, widgetUi.gui.runtime.clock.read())
  let supervisor = rt.supervisor
  if supervisor == nil: return
  syncPreview(rt, m)
  let now = getMonoTime().ticks
  let priorState = supervisor.state
  if rt.session != nil and rt.session.terminal: supervisor.onBeforeRestart = nil
  supervisor.pollTick(now)
  if supervisor.state != priorState:
    bump(m)
  if rt.session != nil: rt.session.poll(artist)
  let replacedPeer = rt.sessionGeneration != supervisor.serverGeneration
  let waitingForConnection = supervisor.serverRunning() and
    (rt.session == nil or (rt.session.closed and rt.session.canReconnect(replacedPeer)))
  if waitingForConnection and now - rt.lastReconnectTicks >= 25_000_000:
    rt.lastReconnectTicks = now
    if rt.session == nil:
      try:
        let session = newRemoteSession(rt.socketPath, waitForHello = true)
        session.setArtist(artist)
        rt.session = session
        rt.sessionGeneration = supervisor.serverGeneration
        registerRemoteSession(widgetId(canvasKey), session)
        rt.mapDirty = true
        bump(m)
      except CatchableError:
        discard
    elif rt.session.tryReconnect(replacedPeer):
      rt.sessionGeneration = supervisor.serverGeneration
      registerRemoteSession(widgetId(canvasKey), rt.session)
      rt.mapDirty = true
  if rt.session != nil and rt.session.connected and supervisor.onBeforeRestart == nil:
    let session = rt.session
    supervisor.onBeforeRestart = proc() =
      if session.connected: session.sendEditorCmd(EditorCmdMsg(kind: ecReloadStop))
  let waitingForFrame = rt.session != nil and not rt.session.closed and
    not rt.session.hasFrame and supervisor.serverRunning()
  if supervisor.needsPoll() or waitingForConnection or waitingForFrame:
    # The update hook runs before beginWidgets advances the frame clock.
    let delay = if waitingForConnection: 25 else: 100
    widgetUi.gui.wakeAt(getMonoTime() + initDuration(milliseconds = delay))
  if rt.session == nil:
    return
  if rt.session.frameSeq() != rt.lastFrameSeq:
    rt.lastFrameSeq = rt.session.frameSeq()
    widgetUi.gui.requestFrame()
  if rt.session.editorStateWatched.value != rt.lastEditorSeq:
    rt.lastEditorSeq = rt.session.editorStateWatched.value
    let st = rt.session.editorState
    if st.hasSelection and st.path.len > 0:
      if st.path != m.selectedPath.value:
        flushInspectorEdits(m, ui)
        selectPath(m, ui, st.path)
    elif st.message.len > 0:
      m.status = st.message
  if (rt.mapDirty or m.mapDirty) and rt.session.connected and not rt.session.closed:
    rt.mapDirty = false
    m.mapDirty = false
    sendMapAndSelection(rt, m)
