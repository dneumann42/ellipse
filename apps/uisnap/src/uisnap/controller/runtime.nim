## canvas runtime: in-process hotload supervisor + dumb-client
## session for the project being edited. Polled once per frame from
## the plugin update hook; selection messages from the canvas are
## applied to the model here.

import std/[monotimes, options, os, times]
import sdl3
import ellipse/fileDialogs
import ellipse/ui/widgets
import ellipse/streaming/hotload
import ellipse/streaming/client
import ellipse/streaming/protocol
import ellipse/streaming/remoteView
import ellipse/overlays/host
import ellipse/uisnap/uisnap
import ../model/[types, lookup, catalog, selection]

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
    lastSessionConnected*: bool
    mapDirty*: bool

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
  rt.socketPath = ""
  rt.lastSessionConnected = false
  rt.lastEditorSeq = 0
  rt.lastFrameSeq = 0

proc startRuntime*(rt: var HotloadRuntime; root, entryRel: string) =
  let sup = newHotloadSupervisor(root, entryRel,
    root / "bin" / ".hotload.sock", "1280x720@1")
  sup.keepServerOnFailure = true
  let rp = addr rt
  sup.onBeforeRestart = proc() =
    if rp[].session != nil and rp[].session.connected:
      rp[].session.sendEditorCmd(EditorCmdMsg(kind: ecReloadStop))
  rt.supervisor = sup
  rt.socketPath = sup.socketPath
  sup.start()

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
    ## capture ended but FinderItem never finalized the drop (its
    ## region didn't rerun on the release frame): finish it here,
    ## the controller routes the outcome when dragSeq dirties it
    let moved = abs(ui.drag.x - ui.drag.fromX) +
      abs(ui.drag.y - ui.drag.fromY)
    let b = widgetUi.gui.widgetBounds(widgetId(canvasKey))
    ui.dragDropKind = if moved < 6.0'f32: dragPicked
      elif b.isSome and b.get.contains(vec2(ui.drag.x, ui.drag.y)):
        dragDropped
      else:
        dragCancelled
    ui.dragDropName = ui.drag.name
    ui.dragDropX = ui.drag.x
    ui.dragDropY = ui.drag.y
    ui.drag.active = false
    ui.drag.wasHeld = false
    ui.dragJustEnded = true
    ui.drag.name = ""
    ui.dragSeq := ui.dragSeq.value + 1
  if rt.supervisor == nil:
    return
  let now = getMonoTime().ticks
  rt.supervisor.pollTick(now)
  if rt.supervisor.state == hsRunning and
      (rt.session == nil or rt.session.closed):
    try:
      rt.session = newRemoteSession(rt.socketPath)
      registerRemoteSession(widgetId(canvasKey), rt.session)
      rt.lastEditorSeq = rt.session.editorStateWatched.value
      rt.lastFrameSeq = rt.session.frameSeq()
      rt.mapDirty = true
    except CatchableError:
      rt.session = nil
  if rt.session == nil:
    return
  let wasConnected = rt.lastSessionConnected
  rt.session.poll(artist)
  if rt.session.connected and not wasConnected:
    rt.mapDirty = true
  rt.lastSessionConnected = rt.session.connected
  if rt.session.frameSeq() != rt.lastFrameSeq:
    rt.lastFrameSeq = rt.session.frameSeq()
    widgetUi.gui.requestFrame()
  if rt.session.closed and rt.supervisor.serverRunning() and
      now - rt.lastReconnectTicks >= 250_000_000:
    rt.lastReconnectTicks = now
    discard rt.session.tryReconnect()
  if rt.session.editorStateWatched.value != rt.lastEditorSeq:
    rt.lastEditorSeq = rt.session.editorStateWatched.value
    let st = rt.session.editorState
    if st.hasSelection and st.path.len > 0:
      selectPath(m, ui, st.path)
    elif st.message.len > 0:
      m.status = st.message
  if (rt.mapDirty or m.mapDirty) and rt.session.connected:
    rt.mapDirty = false
    m.mapDirty = false
    sendMapAndSelection(rt, m)
  if rt.supervisor.building or rt.supervisor.dirty or
      rt.session.closed or rt.supervisor.buildDonePending:
    widgetUi.gui.wakeIn(initDuration(milliseconds = 100))
