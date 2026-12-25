import std/tables
import sdl3
import ../drawing/artist2d
import ../overlays/[types, host]
when defined(windows):
  import ../overlays/nativeStub
else:
  import ../overlays/native
import ./widgetIds
when defined(linux):
  import std/json
  import ../platform/wayland/swayGeometry
  export swayGeometry.SwayGeometry

export types

type
  ExternalOverlayEntry* = ref object
    process*: OverlayProcess
    canvas*: Canvas
    monitor*: OverlayMonitor
    requestedMonitor*: string
    spec*: OverlayWindowSpec
    status*, reported*: OverlayStatus
    onStatus*: proc(status: OverlayStatus) {.closure.}
    dismissed*: string
    dirty*, configured*: bool
    lastPointer*: Vec2
    held*, middleHeld*: bool
    windowActions*: seq[string] ## queued native-window requests for the helper

  ExternalOverlayState* = object
    entries*: OrderedTable[WidgetId, ExternalOverlayEntry]
    retired*: seq[OverlayProcess]
    queuedActions*: Table[WidgetId, seq[string]] ## actions requested before entry exists
    monitors*: seq[OverlayMonitor] ## last enumeration (fullscreen sizing before entry exists)
    workAreas*: Table[string, tuple[x, y, w, h: int32]] ## usable-area cache per monitor id (cleared on display change)
    inputSurface*, keyboardSurface*: WidgetId
    enabled*, displaysChanged*: bool
    parentWindow*: Window
    when defined(linux):
      swayFrame: int
      swayParent: SwayGeometry
      swayTreeFrame*: int
      swayTree*: JsonNode

when defined(linux):
  proc swayPlacement*(state: var ExternalOverlayState; frame: int): SwayGeometry =
    if state.swayFrame != frame:
      state.swayFrame = frame
      state.swayParent = swayWindowGeometry(state.parentWindow)
    state.swayParent

when defined(linux):
  proc swaySurfaceGeometry*(state: var ExternalOverlayState; pid: int;
                            title: string; frame: int): SwayGeometry =
    ## actual on-screen geometry of a helper window (it may have been
    ## dragged by the user away from its requested spec position)
    if state.swayTreeFrame != frame:
      state.swayTreeFrame = frame
      state.swayTree = swayTreeJson()
    if state.swayTree != nil:
      result = swayGeometryOf(state.swayTree, pid, title)

func overlayMonitor*(state: ExternalOverlayState; key: WidgetId): OverlayMonitor =
  let entry = state.entries.getOrDefault(key)
  if entry != nil:
    if entry.status.monitor.len > 0:
      result = selectMonitor(state.monitors, entry.status.monitor)
    if result.id.len == 0:
      result = entry.monitor

proc overlayMonitorFor*(state: ExternalOverlayState; key: WidgetId;
                        presentation: OverlayPresentation): OverlayMonitor =
  result = state.overlayMonitor(key)
  if result.id.len == 0:
    for m in state.monitors:
      if presentation.monitor.len == 0 or m.id == presentation.monitor:
        return m

proc workArea*(state: var ExternalOverlayState; monitor: OverlayMonitor): tuple[x, y, w, h: int32] =
  ## usable area in monitor units (monitor-relative), queried once per
  ## monitor and cached until displays change (no per-frame polling)
  if monitor.id.len == 0:
    return (0'i32, 0'i32, monitor.width, monitor.height)
  if state.workAreas.hasKey(monitor.id):
    return state.workAreas[monitor.id]
  result = monitor.workArea()
  state.workAreas[monitor.id] = result

func overlayStatus*(state: ExternalOverlayState; key: WidgetId): OverlayStatus =
  let entry = state.entries.getOrDefault(key)
  if entry != nil: entry.status else: OverlayStatus()

proc requestWindowAction*(state: var ExternalOverlayState; key: WidgetId; action: string) =
  let entry = state.entries.getOrDefault(key)
  if entry != nil:
    entry.windowActions.add action
  else:
    if key notin state.queuedActions: state.queuedActions[key] = @[]
    state.queuedActions[key].add action

proc takeOverlayDismissal*(state: var ExternalOverlayState; key: WidgetId): string =
  let entry = state.entries.getOrDefault(key)
  if entry != nil: result = move(entry.dismissed)

proc overlayActive*(state: ExternalOverlayState): bool =
  if state.retired.len > 0: return true
  for entry in state.entries.values:
    if entry.process.alive: return true

proc closeOverlays*(state: var ExternalOverlayState; artist: Artist2D) =
  for entry in state.entries.values:
    entry.process.stop()
    if artist != nil and entry.canvas != nil: artist.destroyCanvas(entry.canvas)
  for process in state.retired: process.stop()
  state = ExternalOverlayState()
