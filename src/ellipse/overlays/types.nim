import ../ui/widgetIds

type
  OverlayPlacement* = enum
    overlayInactive, overlayPending, overlayPositioned, overlayLayerAnchored,
    overlayCompositorPlaced, overlayFailed, overlayClosed

  OverlayStatus* = object
    placement*: OverlayPlacement
    detail*: string
    monitor*: string ## output currently occupied by the native window
    width*, height*: int32 ## current native window size in logical units
      ## (reported back after a user resize; 0 = unknown)

  OverlayPresentation* = object
    external*: bool
    relative*: bool
    monitor*: string
    x*, y*: int32
    requireExact*: bool
    windowed*: bool ## persistent regular toplevel window (undocked pane):
      ## not a transient layer surface; no focus-loss dismissal
    resizable*: bool ## native window may be resized by the user; the new
      ## size is reported back via OverlayStatus.width/height
    onTop*: bool ## keep the window above all others (raised on show)
    dragHandle*: WidgetId ## title region for compositor-managed dragging
    anchored*: bool ## relative placement: x/y are offsets (logical units)
      ## from the parent window's origin instead of center/anchor
    fullscreen*: bool ## lay the panel out at fullW x fullH (logical units)
      ## and resize the native window to fill its monitor
    fullW*, fullH*: float32
    onStatus*: proc(status: OverlayStatus) {.closure.}

  OverlayMonitorUnits* = enum
    overlayLogicalCoordinates, overlayPhysicalPixels

  OverlayMonitor* = object
    id*, name*: string
    x*, y*, width*, height*: int32
    scale*: float32
    units*: OverlayMonitorUnits

  OverlayDragArea* = object
    left*, top*, right*, height*: int32 ## logical title area, with right
      ## measured from the right edge of the window

  OverlayWindowSpec* = object
    monitor*, title*: string
    parentHandle*: string
    x*, y*, width*, height*: int32
    requireExact*, modal*, passThrough*, preferLayer*, windowed*: bool
    resizable*, onTop*: bool
    fullscreen*: bool ## application-requested work-area fill
    drag*: OverlayDragArea

proc logicalSize*(monitor: OverlayMonitor): tuple[w, h: float32] =
  ## monitor size in logical coordinates (the units panels are laid out in)
  if monitor.units == overlayPhysicalPixels:
    let scale = max(1'f32, monitor.scale)
    (monitor.width.float32 / scale, monitor.height.float32 / scale)
  else:
    (monitor.width.float32, monitor.height.float32)

proc externalOverlay*(monitor: string; x, y: int32; requireExact = false;
                      onStatus: proc(status: OverlayStatus) {.closure.} = nil): OverlayPresentation =
  ## Offsets from the top-left of the full monitor. An empty monitor uses
  ## the first enumerated monitor. Query overlayMonitors for native units.
  OverlayPresentation(external: true, monitor: monitor, x: x, y: y,
                      requireExact: requireExact, onStatus: onStatus)

proc externalOverlay*(onStatus: proc(status: OverlayStatus) {.closure.} = nil): OverlayPresentation =
  ## Center a dialog over its parent or place a popover at its anchor.
  OverlayPresentation(external: true, relative: true, onStatus: onStatus)
