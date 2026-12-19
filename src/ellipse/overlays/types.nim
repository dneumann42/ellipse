type
  OverlayPlacement* = enum
    overlayInactive, overlayPending, overlayPositioned, overlayLayerAnchored,
    overlayCompositorPlaced, overlayFailed, overlayClosed

  OverlayStatus* = object
    placement*: OverlayPlacement
    detail*: string

  OverlayPresentation* = object
    external*: bool
    relative*: bool
    monitor*: string
    x*, y*: int32
    requireExact*: bool
    windowed*: bool ## persistent regular toplevel window (undocked pane):
      ## not a transient layer surface; no focus-loss dismissal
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

  OverlayWindowSpec* = object
    monitor*, title*: string
    parentHandle*: string
    x*, y*, width*, height*: int32
    requireExact*, modal*, passThrough*, preferLayer*, windowed*: bool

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
