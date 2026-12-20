## canvas runtime: in-process hotload supervisor + dumb-client
## session for the project being edited. Polled once per frame from
## the plugin update hook; selection messages from the canvas are
## applied to the model here.

import std/[monotimes, options, os, strutils, tables, times]
import sdl3
import ellipse/fileDialogs
import ellipse/ui/widgets
import ellipse/streaming/hotload
import ellipse/streaming/client
import ellipse/streaming/protocol
import ellipse/streaming/remoteView
import ellipse/overlays/host
import ellipse/uisnap/uisnap
import ../model/[types, lookup, catalog, selection, previewHarness, project]

import ./inspectorEdits
import ../views/widgetTree

export hotload, protocol

const canvasKey* = "uisnap-canvas"

proc overlayHelperFound*(): bool =
  ## single source of truth: overlays/host.findOverlayHelper
  let helper = findOverlayHelper()
  helper.len > 0 and fileExists(helper)

type
  OptStage* = enum
    osIdle, osPending, osBuilding, osRestarting, osReceiving, osDone, osFailed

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
    ## optimistic canvas: render the patched doc locally while the
    ## real preview app rebuilds; stages drive the corner pie-chart
    ## indicator in views/canvasPane
    optimistic*: bool
    optStage*: OptStage
    stageRev*: Watched[int]
    optGen*: int ## supervisor generation the pending build must pass
    pendingBuild*: bool
    optStartTicks*, buildStartTicks*, buildEndTicks*: int64
    doneTicks*, failTicks*, lastBuildMs*: int64
    lastQuantized*, lastSpin*: int
    defsHashReal*: uint64 ## defs fingerprint of the last real generation
    poolStrings*: Table[string, ref string]
    poolBools*: Table[string, ref bool]
    poolFloats*: Table[string, ref float]
    poolFloat32s*: Table[string, ref float32]
    poolInts*: Table[string, ref int]

proc collectMap(m: EditorModel; el: UiElem; path: seq[int];
                dest: var seq[EditorMapEntry]) =
  if el.kind != ueCall:
    return
  ## every call gets a map entry under the shared elemMapId scheme;
  ## entries the real app cannot resolve (no id-capable box) simply
  ## never hit-test, in both renderers alike
  dest.add EditorMapEntry(path: path, widgetId: elemMapId(el, path),
    name: el.callName, isContainer: isContainerName(m, el.callName))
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
  rt.optimistic = false
  rt.pendingBuild = false
  rt.optStage = osIdle
  rt.optStartTicks = 0
  rt.buildStartTicks = 0
  rt.buildEndTicks = 0
  rt.lastBuildMs = 0
  rt.lastQuantized = -1
  rt.lastSpin = -1
  rt.defsHashReal = 0
  rt.poolStrings = initTable[string, ref string]()
  rt.poolBools = initTable[string, ref bool]()
  rt.poolFloats = initTable[string, ref float]()
  rt.poolFloat32s = initTable[string, ref float32]()
  rt.poolInts = initTable[string, ref int]()

proc startRuntime*(rt: var HotloadRuntime; root, entryRel: string) =
  rt.poolStrings = initTable[string, ref string]()
  rt.poolBools = initTable[string, ref bool]()
  rt.poolFloats = initTable[string, ref float]()
  rt.poolFloat32s = initTable[string, ref float32]()
  rt.poolInts = initTable[string, ref int]()
  rt.defsHashReal = 0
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

proc noteOptimisticCommit(rt: var HotloadRuntime; m: EditorModel)

proc syncPreview*(rt: var HotloadRuntime; m: var EditorModel) =
  ## mirror the model files into the preview copy and point its
  ## entry at the canvas widget (see model/previewHarness); the
  ## hotload watcher rebuilds when a written file changes
  if rt.previewRoot.len == 0 or not m.previewDirty:
    return
  m.previewDirty = false
  noteOptimisticCommit(rt, m)
  try:
    for file in m.files:
      let path = rt.previewRoot / previewRelPath(m, file.path)
      let source = renderDocPreview(file.doc, m.previewWidget.value,
        m.knownWidgets)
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

proc syncScratchPreview*(rt: var HotloadRuntime; m: var EditorModel) =
  ## old name kept for callers outside the runtime poll loop
  syncPreview(rt, m)

proc setOptStage(rt: var HotloadRuntime; stage: OptStage) =
  if rt.optStage == stage:
    return
  rt.optStage = stage
  rt.stageRev := rt.stageRev.value + 1

proc noteOptimisticCommit(rt: var HotloadRuntime; m: EditorModel) =
  ## a dirty batch is about to mirror into the preview copy: start
  ## (or restart) the optimistic bridge to the next real generation.
  ## Suppressed when widget definitions changed since that generation
  ## was built — custom widgets always wait for the full reload.
  rt.pendingBuild = true
  rt.optGen = if rt.supervisor != nil: rt.supervisor.serverGeneration else: 0
  rt.optStartTicks = getMonoTime().ticks
  rt.buildStartTicks = 0
  rt.buildEndTicks = 0
  rt.lastQuantized = -1
  rt.lastSpin = -1
  if rt.defsHashReal == 0:
    rt.defsHashReal = defsHash(m)
  rt.optimistic = rt.supervisor != nil and rt.previewRoot.len > 0 and
    defsHash(m) == rt.defsHashReal
  setOptStage(rt, osPending)

proc optProgress*(rt: HotloadRuntime; nowTicks: int64): float32 =
  ## completion fraction for the corner pie indicator; the building
  ## span is estimated from the last successful build duration
  case rt.optStage
  of osIdle:
    0'f32
  of osFailed, osDone:
    1'f32
  of osPending:
    let el = (nowTicks - rt.optStartTicks).float64 / 250_000_000.0
    0.05'f32 + 0.20'f32 * clamp(el.float32, 0'f32, 1'f32)
  of osBuilding:
    if rt.lastBuildMs > 0 and rt.buildStartTicks > 0:
      let el = (nowTicks - rt.buildStartTicks).float64 / 1_000_000.0
      0.25'f32 + 0.54'f32 *
        clamp((el / rt.lastBuildMs.float64).float32, 0'f32, 1'f32)
    else:
      0.52'f32
  of osRestarting:
    0.82'f32
  of osReceiving:
    0.93'f32

proc pollOptimistic(rt: var HotloadRuntime; m: var EditorModel;
                    nowTicks: int64) =
  let sup = rt.supervisor
  if sup == nil:
    return
  if rt.defsHashReal == 0:
    rt.defsHashReal = defsHash(m)
  if sup.building:
    if rt.buildStartTicks == 0 and rt.pendingBuild:
      rt.buildStartTicks = nowTicks
  elif rt.buildStartTicks > 0:
    rt.lastBuildMs = max(1'i64, (nowTicks - rt.buildStartTicks) div 1_000_000)
    rt.buildStartTicks = 0
    rt.buildEndTicks = nowTicks
  if not rt.pendingBuild:
    if rt.optStage == osDone and nowTicks - rt.doneTicks > 300_000_000:
      setOptStage(rt, osIdle)
    elif rt.optStage == osFailed and nowTicks - rt.failTicks > 3_500_000_000:
      setOptStage(rt, osIdle)
    return
  let genAdvanced = sup.serverGeneration > rt.optGen
  if sup.state == hsFailed and not sup.building:
    rt.pendingBuild = false
    rt.optimistic = false
    rt.failTicks = nowTicks
    setOptStage(rt, osFailed)
    m.status = "build failed - canvas shows last built version"
    bump(m)
  elif genAdvanced and not sup.building and not sup.dirty and
      rt.session != nil and rt.session.connected and rt.session.hasFrame:
    ## a newer edit may already be queued behind this build; only
    ## the latest generation satisfies the pending commit
    rt.pendingBuild = false
    rt.optimistic = false
    rt.defsHashReal = defsHash(m)
    rt.doneTicks = nowTicks
    setOptStage(rt, osDone)
  elif sup.building:
    setOptStage(rt, osBuilding)
  elif genAdvanced:
    setOptStage(rt, osReceiving)
  elif rt.buildEndTicks > 0:
    setOptStage(rt, osRestarting)
  elif sup.dirty:
    setOptStage(rt, osPending)
  ## rerun the canvas pane when the quantized pie fraction moves
  ## (or the indeterminate sweep advances)
  let q = int(optProgress(rt, nowTicks) * 50'f32)
  let spinQ = if rt.optStage == osBuilding and rt.lastBuildMs == 0:
    int((nowTicks div 100_000_000) mod 10) else: -1
  if q != rt.lastQuantized or spinQ != rt.lastSpin:
    rt.lastQuantized = q
    rt.lastSpin = spinQ
    rt.stageRev := rt.stageRev.value + 1

proc canvasMapEntries*(m: EditorModel): seq[EditorMapEntry] =
  ## selection map for the preview widget (the optimistic tree has
  ## the same explicit ids, so local hit-testing reuses it)
  let (ok, w) = previewWidgetView(m)
  if not ok:
    return
  for i, el in w.body:
    collectMap(m, el, @[i], result)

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
  pollOptimistic(rt, m, now)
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
