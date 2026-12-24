import std/[monotimes, options, os, times]
import bumpy
import ../applications
import ../orders
import ../platform/fdwatch
import ../ui/widgets/tooltip
import ./protocol
import ./serverHost
import ../ui/widgetIds

const
  StreamDefaultFont = staticRead("../../../assets/fonts/inter/Inter-Regular.ttf")
  StreamSymbolFont = staticRead("../../../assets/fonts/dejavu/DejaVuSans-Symbols.ttf")
  StreamIconFont = staticRead("../../../assets/fonts/lucide/lucide.ttf")

proc clearStreamEdges(input: var WidgetInput) =
  input.pressed = none(Vec2)
  input.pointerReleased = none(Vec2)
  input.pressedButton = PointerButton.None
  input.releasedButton = PointerButton.None
  input.wheel = vec2(0, 0)
  input.keys.setLen(0)
  input.released.setLen(0)

var streamPresenter: StreamPresenter
var streamLastScene: EllipseScene = InvalidScene

proc currentStreamHost*(): StreamServerHost =
  ## host of the active stream presenter, nil when not headless-streaming
  if streamPresenter == nil: nil else: streamPresenter.host

## uisnap editor bridge state: selection map + resolved selection for
## the dumb-client editor. Lives here (not a separate plugin module)
## so generated apps import serverPlugin exactly once — a second
## import edge duplicates StreamHost hook registration under IC.
var editorMap: seq[EditorMapEntry]
var editorRects: seq[Option[Rect]]
var editorRectIds: seq[WidgetId]
var editorSelected: seq[int]
var editorHasSelection: bool
var editorPendingSelect: bool
var editorPendingX, editorPendingY: float32
when defined(ellipseEditorPreview):
  var editorConnected: bool
  var editorHoverBounds: seq[bumpy.Rect]

proc editorMixKey(a, b: uint64): uint64 =
  ## mirrors runtime.mixKey (region identity derivation)
  var z = (a xor b) + 0x9E3779B97F4A7C15'u64
  z = (z xor (z shr 30)) * 0xBF58476D1CE4E5B9'u64
  z = (z xor (z shr 27)) * 0x94D049BB133111EB'u64
  z xor (z shr 31)

proc editorRegionId(name, idStr: string): WidgetId =
  ## Region widgets register bounds under an automatic id derived
  ## from (widget name, explicit id); recompute it for lookup.
  var h = 2166136261'u32
  for ch in name:
    h = (h xor uint32(ord(ch))) * 16777619'u32
  let key = editorMixKey(eventIdentity(widgetId(idStr)), uint64(h))
  automaticWidgetId(name, int(key shr 1))

proc editorBounds(ui: var WidgetUi; entry: EditorMapEntry):
    tuple[id: WidgetId, bounds: Option[Rect]] =
  let direct = ui.gui.widgetBounds(widgetId(entry.widgetId))
  if direct.isSome:
    return (widgetId(entry.widgetId), direct)
  if entry.name.len > 0:
    let regionId = editorRegionId(entry.name, entry.widgetId)
    return (regionId, ui.gui.widgetBounds(regionId))
  (WidgetId(), direct)

proc resolveEditorSelect(host: StreamServerHost) =
  let point = vec2(editorPendingX, editorPendingY)
  var best = -1
  var bestDepth = -1
  for i, entry in editorMap:
    if i >= editorRects.len or editorRects[i].isNone: continue
    if editorRects[i].get.contains(point) and
        entry.path.len >= bestDepth:
      best = i
      bestDepth = entry.path.len
  if best >= 0:
    editorSelected = editorMap[best].path
    editorHasSelection = true
    host.queueEditorState(EditorStateMsg(
      hasSelection: true, path: editorSelected, message: "selected"))
  else:
    editorHasSelection = false
    editorSelected = @[]
    host.queueEditorState(EditorStateMsg(
      hasSelection: false, message: "no widget at point"))
  editorPendingSelect = false

proc processEditorCmds(app: var Application; ui: var WidgetUi;
                       host: StreamServerHost) =
  for cmd in host.takeEditorCmds():
    case cmd:
    of None:
      discard
    of SetMap(map):
      when defined(ellipseEditorPreview):
        editorConnected = true
      editorMap = map
      editorRects = newSeq[Option[Rect]](map.len)
      editorRectIds = newSeq[WidgetId](map.len)
      ui.gui.requestFrame()
    of SetSelection(path):
      editorSelected = path
      editorHasSelection = path.len > 0
      ui.gui.requestFrame()
    of SelectAt(x, y):
      ## Resolve against the widget bounds when preparing the next frame.
      editorPendingSelect = true
      editorPendingX = x
      editorPendingY = y
      ui.gui.requestFrame()
    of ReloadStop:
      app.stop(ShutdownReload)

plugin StreamHost:
  proc load*(app: Application, ui: var WidgetUi, artist: Artist2D) {.order: EllipseGuiLoad.} =
    if not app.headless: return
    let host = newStreamServerHost(app.streamPath)
    setFdWakeCallback(signalFdReady, cast[pointer](host))
    streamPresenter = newStreamPresenter(host, app.streamLogicalSize, app.streamScale)
    if ui.font == nil:
      ui.font = artist.loadWidgetFontData(StreamDefaultFont,
        fallbacks = [StreamSymbolFont], icons = [StreamIconFont])
    if ui.theme == WidgetTheme():
      ui.theme = darkWidgets()
    if ui.tipDelay == initDuration(milliseconds = 0):
      ui.tipDelay = DefaultTipDelay
    if getEnv("ELLIPSE_DEBUG").len > 0 and getEnv("ELLIPSE_DEBUG") != "0":
      ui.gui.debug = true

  proc update*(app: var Application, ui: var WidgetUi, uiInput: var WidgetInput,
               artist: Artist2D, root: var WidgetNode, scenes: SceneStack) {.order: EllipseGuiUpdate.} =
    if not app.headless or streamPresenter == nil: return
    let presenter = streamPresenter
    let currentScene = scenes.currentScene()
    if currentScene != streamLastScene:
      streamLastScene = currentScene
      ui.gui.damageAll()
      ui.gui.invalidateAll()
      ui.gui.requestFrame()
    clearStreamEdges(uiInput)
    var waitMs = -1
    if ui.gui.frameWanted():
      waitMs = 0
    else:
      let wake = ui.gui.nextWake()
      if wake.isSome:
        let remaining = int((wake.get - getMonoTime().ticks + 999_999) div 1_000_000)
        waitMs = max(0, remaining)
    # Keep the idle update cadence for plugins that own a descriptor.
    # Readiness itself signals this wait immediately.
    if hasFdWatches():
      waitMs = if waitMs < 0: FdWatchIntervalMs else: min(waitMs, FdWatchIntervalMs)
    discard presenter.host.waitForWork(waitMs, presenter.seenGen, presenter.wantsSend())
    runReadyFds(discardWakeEvent = true)
    var changed = presenter.drainMessages(artist, ui, uiInput)
    if presenter.host.quitRequested():
      app.stop()
      changed = true
    processEditorCmds(app, ui, presenter.host)
    presenter.ensureCanvas(artist, ui)
    ui.routeInput(uiInput)
    presenter.syncStreamCursor(ui)
    when defined(ellipseEditorPreview):
      let hoverBounds = if editorConnected and presenter.focus.pointerInside and
                          presenter.focus.windowFocused:
                          ui.gui.runtime.previewContainersAt(presenter.lastPointer)
                        else: @[]
      if hoverBounds != editorHoverBounds:
        editorHoverBounds = hoverBounds
        changed = true
    guiActive = changed or ui.gui.frameWanted()
    if not guiActive: presenter.sendPending(artist)
    if guiActive and not app.stopped:
      root = WidgetNode()
      ui.beginWidgets(presenter.viewportRect, presenter.viewportRect, uiInput)

  proc buildUi*(ui: var WidgetUi) {.order: EllipseBuildUi.} =
    if streamPresenter == nil: return
    if editorRects.len != editorMap.len:
      editorRects = newSeq[Option[Rect]](editorMap.len)
      editorRectIds = newSeq[WidgetId](editorMap.len)
    for i, entry in editorMap:
      let (rid, bounds) = editorBounds(ui, entry)
      editorRectIds[i] = rid
      editorRects[i] = bounds
    if editorPendingSelect:
      resolveEditorSelect(streamPresenter.host)
    when defined(ellipseEditorPreview):
      for bounds in editorHoverBounds:
        ui.gui.paint(bounds, outline(ui.theme.muted))
    if editorHasSelection:
      for i, entry in editorMap:
        if entry.path == editorSelected and editorRects[i].isSome:
          ui.gui.paint(editorRectIds[i], outline(ui.theme.accent))
          break

  proc draw*(ui: var WidgetUi, artist: Artist2D) {.order: EllipseGuiDraw.} =
    if streamPresenter != nil:
      streamPresenter.paintFrame(ui, artist)

  proc afterPresent*(artist: Artist2D) =
    if streamPresenter != nil:
      streamPresenter.sendPending(artist)

  proc unload*(app: Application) =
    if app.headless and streamPresenter != nil:
      setFdWakeCallback(nil, nil)
      streamPresenter.host.close()
      streamPresenter = nil
