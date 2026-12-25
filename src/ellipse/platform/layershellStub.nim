## Windows stub for the Wayland layer-shell module: layer panels are
## unsupported, every attach fails so callers fall back to plain windows.

type
  WlDisplay* {.pure.} = object
  WlProxy* {.pure.} = object

  Edge* = enum
    Top, Bottom, Left, Right

  LayerLevel* = enum
    Background, Bottom, Top, Overlay

  KeyboardMode* = enum
    None, Exclusive, OnDemand

  LayerConfig* = object
    enabled*: bool
    edge*: Edge = Edge.Top
    level*: LayerLevel = LayerLevel.Top
    thickness*: int32 = 32
    length*: int32 = 0
    exclusive*: int32 = -1
    margin*: int32 = 0
    keyboard*: KeyboardMode = KeyboardMode.OnDemand
    namespace*: string = "ellipse"
    anchorEnd*: bool = false
    marginEnd*: int32 = 0
    output*: string = ""
    transparent*: bool = false
    deferAttach*: bool = false

  LayerPlacement* = object
    x*, y*, width*, height*: int32

  LayerOutput* = object
    name*, description*: string
    width*, height*: int32
    x*, y*: int32
    scale*: int32

  LayerShell* = ref object

const
  AnchorTop = 1'i32
  AnchorBottom = 2'i32
  AnchorLeft = 4'i32
  AnchorRight = 8'i32

proc anchorFor*(edge: Edge; spanning: bool): int32 =
  case edge
  of Top:
    result = AnchorTop
    if spanning: result = result or AnchorLeft or AnchorRight
  of Bottom:
    result = AnchorBottom
    if spanning: result = result or AnchorLeft or AnchorRight
  of Left:
    result = AnchorLeft
    if spanning: result = result or AnchorTop or AnchorBottom
  of Right:
    result = AnchorRight
    if spanning: result = result or AnchorTop or AnchorBottom

proc requestSize*(cfg: LayerConfig): tuple[width, height: int32] =
  let along = if cfg.length > 0: cfg.length else: 0'i32
  case cfg.edge
  of Top, Bottom: (along, cfg.thickness)
  of Left, Right: (cfg.thickness, along)

proc newLayerShell*(): LayerShell =
  LayerShell()

proc discoverOutputs*(ls: LayerShell; display: ptr WlDisplay): bool = false

proc layerShellAvailable*(ls: LayerShell; display: ptr WlDisplay): bool = false

proc outputInfo*(ls: LayerShell): seq[LayerOutput] = @[]

proc ignorePointer*(ls: LayerShell; surface: ptr WlProxy): bool = false

proc setLayerOutput*(ls: LayerShell; name: string): bool = false

proc attachLayer*(ls: LayerShell; display: ptr WlDisplay;
                  surface: ptr WlProxy; cfg: LayerConfig;
                  placement: ptr LayerPlacement = nil): bool = false

proc takeLayerSize*(ls: LayerShell): tuple[changed: bool, width, height: int32] =
  (false, 0'i32, 0'i32)

proc requestLayerSize*(ls: LayerShell; width, height: int32): bool = false

proc remarginLayer*(ls: LayerShell; top, right, bottom, left: int32): bool = false

proc commitLayer*(ls: LayerShell) = discard

proc layerClosed*(ls: LayerShell): bool = false

proc layerAttached*(ls: LayerShell): bool = false

proc destroyLayer*(ls: LayerShell) = discard
