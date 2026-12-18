## Attach the layer role to SDL's roleless wl_surface on SDL's own
## display, so SDL keeps input/rendering. One LayerShell per surface.

import ../wayland/client
import ./wayland/wlrLayerShell
export client, wlrLayerShell

type
  Edge* = enum
    edgeTop, edgeBottom, edgeLeft, edgeRight

  LayerLevel* = enum
    layerBackground, layerBottom, layerTop, layerOverlay

  KeyboardMode* = enum
    keyboardNone, keyboardExclusive, keyboardOnDemand

  LayerConfig* = object
    ## thickness = size across the edge; exclusive -1 = thickness,
    ## 0 = overlap, >0 = px reserved.
    enabled*: bool
    edge*: Edge = edgeTop
    level*: LayerLevel = layerTop
    thickness*: int32 = 32
    length*: int32 = 0
    exclusive*: int32 = -1
    margin*: int32 = 0
    keyboard*: KeyboardMode = keyboardOnDemand
    namespace*: string = "ellipse"
    anchorEnd*: bool = false
    marginEnd*: int32 = 0
    output*: string = ""
    transparent*: bool = false
    deferAttach*: bool = false ## attach role later; river WM must bind
                              ## its layer-shell global first

const
  AnchorTop = 1'i32
  AnchorBottom = 2'i32
  AnchorLeft = 4'i32
  AnchorRight = 8'i32

proc anchorFor*(edge: Edge; spanning: bool): int32 =
  case edge
  of edgeTop:
    result = AnchorTop
    if spanning: result = result or AnchorLeft or AnchorRight
  of edgeBottom:
    result = AnchorBottom
    if spanning: result = result or AnchorLeft or AnchorRight
  of edgeLeft:
    result = AnchorLeft
    if spanning: result = result or AnchorTop or AnchorBottom
  of edgeRight:
    result = AnchorRight
    if spanning: result = result or AnchorTop or AnchorBottom

proc requestSize*(cfg: LayerConfig): tuple[width, height: int32] =
  let along = if cfg.length > 0: cfg.length else: 0'i32
  case cfg.edge
  of edgeTop, edgeBottom: (along, cfg.thickness)
  of edgeLeft, edgeRight: (cfg.thickness, along)

type
  LayerShell* = ref object
    display: ptr WlDisplay
    registry: ptr WlProxy
    shell: ptr WlProxy
    shellVersion: uint32
    layer: ptr WlProxy
    surface: ptr WlProxy ## owned by SDL, never destroyed here
    outputs: seq[tuple[proxy: ptr WlProxy, name: string]]
    wantOutput: string
    configuredW, configuredH: int32
    configured: bool
    sizeChanged: bool
    closedFlag: bool
    registryListener: WlRegistryListener
    outputListener: WlOutputListener
    layerListener: ZwlrLayerSurfaceListener

proc lsData(ls: LayerShell): pointer {.inline.} =
  cast[pointer](ls)

proc onRegistryGlobal(data: pointer; registry: ptr WlProxy; name: uint32;
                      iface: cstring; version: uint32) {.cdecl.} =
  let ls = cast[LayerShell](data)
  if ls == nil or iface == nil: return
  let ifName = $iface
  if ifName == "zwlr_layer_shell_v1" and ls.shell == nil:
    ls.shellVersion = min(version, 5'u32)
    ls.shell = bindGlobal(registry, name, addr zwlrLayerShellInterface,
                          ls.shellVersion)
  elif ifName == "wl_output":
    for entry in ls.outputs:
      if entry.proxy == nil: discard
    let v = min(version, 4'u32)
    let outProxy = bindGlobal(registry, name, addr wlOutputInterface, v)
    if outProxy != nil:
      setUserData(outProxy, lsData(ls))
      if addListener(outProxy, unsafeAddr ls.outputListener, lsData(ls)):
        ls.outputs.add (proxy: outProxy, name: "")

proc onRegistryGlobalRemove(data: pointer; registry: ptr WlProxy;
                            name: uint32) {.cdecl.} =
  discard (data, registry, name)

proc onOutputName(data: pointer; output: ptr WlProxy; name: cstring) {.cdecl.} =
  let ls = cast[LayerShell](data)
  if ls == nil or name == nil: return
  for entry in ls.outputs.mitems:
    if entry.proxy == output:
      entry.name = $name

proc noopOutput(data: pointer; output: ptr WlProxy) {.cdecl.} =
  discard (data, output)

proc noopOutputGeom(data: pointer; output: ptr WlProxy; x, y, a, b, c: cint;
                    make, model: cstring; t: cint) {.cdecl.} =
  discard (data, output, x, y, a, b, c, make, model, t)

proc noopOutputMode(data: pointer; output: ptr WlProxy; flags: uint32;
                    w, h, refresh: cint) {.cdecl.} =
  discard (data, output, flags, w, h, refresh)

proc noopOutputScale(data: pointer; output: ptr WlProxy; factor: cint) {.cdecl.} =
  discard (data, output, factor)

proc noopOutputDesc(data: pointer; output: ptr WlProxy;
                    description: cstring) {.cdecl.} =
  discard (data, output, description)

proc onLayerConfigure(data: pointer; layer: ptr WlProxy; serial, width,
                      height: uint32) {.cdecl.} =
  let ls = cast[LayerShell](data)
  if ls == nil: return
  layerSurfaceAckConfigure(layer, serial)
  if not ls.configured or int32(width) != ls.configuredW or
      int32(height) != ls.configuredH:
    ls.sizeChanged = true
  ls.configuredW = int32(width)
  ls.configuredH = int32(height)
  ls.configured = true

proc onLayerClosed(data: pointer; layer: ptr WlProxy) {.cdecl.} =
  let ls = cast[LayerShell](data)
  if ls == nil: return
  ls.closedFlag = true

proc newLayerShell*(): LayerShell =
  result = LayerShell()
  result.registryListener = WlRegistryListener(
    global: onRegistryGlobal, globalRemove: onRegistryGlobalRemove)
  result.outputListener = WlOutputListener(
    geometry: noopOutputGeom, mode: noopOutputMode, done: noopOutput,
    scale: noopOutputScale, name: onOutputName,
    description: noopOutputDesc)
  result.layerListener = ZwlrLayerSurfaceListener(
    configure: onLayerConfigure, closed: onLayerClosed)

proc layerShellAvailable*(ls: LayerShell; display: ptr WlDisplay): bool =
  if ls == nil or display == nil: return false
  when defined(linux):
    ensureLayerShellTables()
    if ls.registry != nil:
      return ls.shell != nil
    ls.display = display
    ls.registry = displayRegistry(display)
    if ls.registry == nil: return false
    if not addListener(ls.registry, unsafeAddr ls.registryListener, lsData(ls)):
      return false
    discard displayRoundtrip(display)
    result = ls.shell != nil

proc setLayerOutput*(ls: LayerShell; name: string): bool =
  ## False just means the name is unknown yet; attach still proceeds.
  ls.wantOutput = name
  if name.len == 0: return true
  for entry in ls.outputs:
    if entry.name == name: return true
  false

proc attachLayer*(ls: LayerShell; display: ptr WlDisplay;
                  surface: ptr WlProxy; cfg: LayerConfig): bool =
  if ls == nil or surface == nil: return false
  when defined(linux):
    if not layerShellAvailable(ls, display): return false
    discard setLayerOutput(ls, cfg.output)
    if ls.wantOutput.len > 0:
      # wl_output.name lags the roundtrip; river rejects null-output
      # surfaces, so wait (bounded) for the wanted name.
      var nameTries = 0
      while nameTries < 50:
        var named = false
        for entry in ls.outputs:
          if entry.name == ls.wantOutput: named = true
        if named: break
        if not displayRoundtrip(display): break
        inc nameTries
    var output: ptr WlProxy = nil
    if ls.wantOutput.len > 0:
      for entry in ls.outputs:
        if entry.name == ls.wantOutput:
          output = entry.proxy
          break
    ls.surface = surface
    let (w, h) = requestSize(cfg)
    let excl = if cfg.exclusive < 0: cfg.thickness else: cfg.exclusive
    var namespace = cfg.namespace
    if namespace.len == 0: namespace = "ellipse"
    ls.layer = getLayerSurface(ls.shell, surface, output,
                               uint32(ord(cfg.level)), namespace.cstring)
    if ls.layer == nil: return false
    if not addListener(ls.layer, unsafeAddr ls.layerListener, lsData(ls)):
      return false
    var mt, mr, mb, ml = 0'i32
    case cfg.edge
    of edgeTop: mt = cfg.margin
    of edgeBottom: mb = cfg.margin
    of edgeLeft: ml = cfg.margin
    of edgeRight: mr = cfg.margin
    var anchor = anchorFor(cfg.edge, cfg.length <= 0)
    if cfg.anchorEnd:
      case cfg.edge
      of edgeTop, edgeBottom:
        anchor = anchor or AnchorRight
        mr = cfg.marginEnd
      of edgeLeft, edgeRight:
        anchor = anchor or AnchorBottom
        mb = cfg.marginEnd
    layerSurfaceSetAnchor(ls.layer, uint32(anchor))
    layerSurfaceSetSize(ls.layer, uint32(w), uint32(h))
    layerSurfaceSetExclusiveZone(ls.layer, excl)
    layerSurfaceSetMargin(ls.layer, mt, mr, mb, ml)
    var kb = uint32(ord(cfg.keyboard))
    if kb == 2 and ls.shellVersion < 4: kb = 0
    layerSurfaceSetKeyboardInteractivity(ls.layer, kb)
    surfaceCommit(surface)
    discard flushDisplay(display)
    var tries = 0
    while not ls.configured and not ls.closedFlag and tries < 50:
      if not displayRoundtrip(display): return false
      inc tries
    result = ls.configured and not ls.closedFlag

proc takeLayerSize*(ls: LayerShell): tuple[changed: bool, width, height: int32] =
  if ls == nil: return (false, 0'i32, 0'i32)
  result = (ls.sizeChanged, ls.configuredW, ls.configuredH)
  ls.sizeChanged = false

proc requestLayerSize*(ls: LayerShell; width, height: int32): bool =
  if ls == nil or ls.layer == nil: return false
  layerSurfaceSetSize(ls.layer, uint32(width), uint32(height))
  true

proc remarginLayer*(ls: LayerShell; top, right, bottom, left: int32): bool =
  if ls == nil or ls.layer == nil: return false
  layerSurfaceSetMargin(ls.layer, top, right, bottom, left)
  true

proc layerClosed*(ls: LayerShell): bool =
  ls != nil and ls.closedFlag

proc layerAttached*(ls: LayerShell): bool =
  ls != nil and ls.layer != nil

proc destroyLayer*(ls: LayerShell) =
  if ls == nil: return
  if ls.layer != nil:
    layerSurfaceDestroy(ls.layer)
    ls.layer = nil
  for entry in ls.outputs:
    destroyProxy(entry.proxy)
  ls.outputs.setLen(0)
  if ls.shell != nil:
    layerShellDestroy(ls.shell)
    ls.shell = nil
  if ls.registry != nil:
    destroyProxy(ls.registry)
    ls.registry = nil
