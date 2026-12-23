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
    transparent*: bool = false ## alpha-preserving present via wl_shm
                              ## (SDL GPU cannot claim transparent windows;
                              ## see docs/transparent-windows.md)
    deferAttach*: bool = false ## attach role later; river WM must bind
                              ## its layer-shell global first

  LayerPlacement* = object
    x*, y*, width*, height*: int32

  LayerOutput* = object
    proxy: ptr WlProxy
    logical: ptr WlProxy
    global: uint32
    name*, description*: string
    width*, height*, x*, y*: int32
    modeW, modeH, transform: int32
    scale*: int32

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
    compositor: ptr WlProxy
    layer: ptr WlProxy
    surface: ptr WlProxy ## owned by SDL, never destroyed here
    outputs: seq[LayerOutput]
    outputManager: ptr WlProxy
    wantOutput: string
    configuredW, configuredH: int32
    configured: bool
    sizeChanged: bool
    closedFlag: bool
    registryListener: WlRegistryListener
    outputListener: WlOutputListener
    layerListener: ZwlrLayerSurfaceListener

type LogicalOutputListener = object
  position, size: proc(data: pointer; output: ptr WlProxy; x, y: cint) {.cdecl.}
  done: proc(data: pointer; output: ptr WlProxy) {.cdecl.}
  name, description: proc(data: pointer; output: ptr WlProxy; value: cstring) {.cdecl.}

var
  logicalOutputIface, outputManagerIface: WlInterface
  logicalRequests: array[1, WlMessage]
  managerRequests: array[2, WlMessage]
  logicalEvents: array[5, WlMessage]
  outputArgs: array[2, ptr WlInterface]
  noArgs: array[2, ptr WlInterface]
  logicalListener: LogicalOutputListener

when defined(linux):
  var compositorIface {.importc: "wl_compositor_interface", header: "<wayland-client.h>".}: WlInterface
  var regionIface {.importc: "wl_region_interface", header: "<wayland-client.h>".}: WlInterface

proc beginOutputInfo(ls: LayerShell; entry: var LayerOutput) =
  entry.logical = marshalConstructorVersioned(ls.outputManager, 1,
    addr logicalOutputIface, proxyVersion(ls.outputManager),
    [argNewId(), argObject(entry.proxy)])
  discard addListener(entry.logical, addr logicalListener, cast[pointer](ls))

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
  elif ifName == "wl_compositor" and ls.compositor == nil:
    when defined(linux):
      ls.compositor = bindGlobal(registry, name, addr compositorIface, 1)
  elif ifName == "zxdg_output_manager_v1" and ls.outputManager == nil:
    ls.outputManager = bindGlobal(registry, name, addr outputManagerIface, min(version, 2'u32))
    for entry in ls.outputs.mitems: ls.beginOutputInfo(entry)
  elif ifName == "wl_output":
    let v = min(version, 4'u32)
    let outProxy = bindGlobal(registry, name, addr wlOutputInterface, v)
    if outProxy != nil:
      setUserData(outProxy, lsData(ls))
      if addListener(outProxy, unsafeAddr ls.outputListener, lsData(ls)):
        ls.outputs.add LayerOutput(proxy: outProxy, global: name, scale: 1)
        if ls.outputManager != nil: ls.beginOutputInfo(ls.outputs[^1])
      else:
        destroyProxy(outProxy)

proc releaseOutput(entry: LayerOutput) =
  if entry.logical != nil:
    marshal(entry.logical, 0, [])
    destroyProxy(entry.logical)
  if proxyVersion(entry.proxy) >= 3: marshal(entry.proxy, 0, [])
  destroyProxy(entry.proxy)

proc onRegistryGlobalRemove(data: pointer; registry: ptr WlProxy;
                            name: uint32) {.cdecl.} =
  let ls = cast[LayerShell](data)
  for i, entry in ls.outputs:
    if entry.global == name:
      releaseOutput(entry)
      ls.outputs.delete(i)
      break

proc onOutputName(data: pointer; output: ptr WlProxy; name: cstring) {.cdecl.} =
  let ls = cast[LayerShell](data)
  if ls == nil or name == nil: return
  for entry in ls.outputs.mitems:
    if entry.proxy == output or entry.logical == output:
      entry.name = $name

proc noopOutput(data: pointer; output: ptr WlProxy) {.cdecl.} =
  discard (data, output)

proc onOutputGeom(data: pointer; output: ptr WlProxy; x, y, a, b, c: cint;
                    make, model: cstring; t: cint) {.cdecl.} =
  for entry in cast[LayerShell](data).outputs.mitems:
    if entry.proxy == output:
      entry.transform = t
      if entry.logical == nil: (entry.x, entry.y) = (x, y)
      if entry.description.len == 0 and model != nil: entry.description = $model

proc onOutputMode(data: pointer; output: ptr WlProxy; flags: uint32;
                    w, h, refresh: cint) {.cdecl.} =
  if (flags and 1) == 0: return
  for entry in cast[LayerShell](data).outputs.mitems:
    if entry.proxy == output: (entry.modeW, entry.modeH) = (w, h)

proc onOutputScale(data: pointer; output: ptr WlProxy; factor: cint) {.cdecl.} =
  for entry in cast[LayerShell](data).outputs.mitems:
    if entry.proxy == output: entry.scale = max(1, factor)

proc onOutputDesc(data: pointer; output: ptr WlProxy;
                    description: cstring) {.cdecl.} =
  if description == nil: return
  for entry in cast[LayerShell](data).outputs.mitems:
    if entry.proxy == output or entry.logical == output: entry.description = $description

proc onLogicalPosition(data: pointer; output: ptr WlProxy; x, y: cint) {.cdecl.} =
  for entry in cast[LayerShell](data).outputs.mitems:
    if entry.logical == output: (entry.x, entry.y) = (x, y)

proc onLogicalSize(data: pointer; output: ptr WlProxy; w, h: cint) {.cdecl.} =
  for entry in cast[LayerShell](data).outputs.mitems:
    if entry.logical == output: (entry.width, entry.height) = (w, h)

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
    geometry: onOutputGeom, mode: onOutputMode, done: noopOutput,
    scale: onOutputScale, name: onOutputName,
    description: onOutputDesc)
  result.layerListener = ZwlrLayerSurfaceListener(
    configure: onLayerConfigure, closed: onLayerClosed)

proc discoverOutputs*(ls: LayerShell; display: ptr WlDisplay): bool =
  if ls == nil or display == nil: return false
  when defined(linux):
    ensureLayerShellTables()
    if ls.registry != nil: return not displayError(display)
    if outputManagerIface.name == nil:
      logicalRequests[0] = WlMessage(name: "destroy", signature: "", types: addr noArgs[0])
      logicalEvents = [
        WlMessage(name: "logical_position", signature: "ii", types: addr noArgs[0]),
        WlMessage(name: "logical_size", signature: "ii", types: addr noArgs[0]),
        WlMessage(name: "done", signature: "", types: addr noArgs[0]),
        WlMessage(name: "name", signature: "2s", types: addr noArgs[0]),
        WlMessage(name: "description", signature: "2s", types: addr noArgs[0])]
      logicalOutputIface = WlInterface(name: "zxdg_output_v1", version: 2,
        methodCount: 1, methods: addr logicalRequests[0], eventCount: 5, events: addr logicalEvents[0])
      outputArgs = [addr logicalOutputIface, addr wlOutputInterface]
      managerRequests = [logicalRequests[0],
        WlMessage(name: "get_xdg_output", signature: "no", types: addr outputArgs[0])]
      outputManagerIface = WlInterface(name: "zxdg_output_manager_v1", version: 2,
        methodCount: 2, methods: addr managerRequests[0])
      logicalListener = LogicalOutputListener(position: onLogicalPosition,
        size: onLogicalSize, done: noopOutput, name: onOutputName, description: onOutputDesc)
    ls.display = display
    ls.registry = displayRegistry(display)
    if ls.registry == nil: return false
    if not addListener(ls.registry, unsafeAddr ls.registryListener, lsData(ls)):
      return false
    result = displayRoundtrip(display) and displayRoundtrip(display)

proc layerShellAvailable*(ls: LayerShell; display: ptr WlDisplay): bool =
  ls.discoverOutputs(display) and ls.shell != nil

proc outputInfo*(ls: LayerShell): seq[LayerOutput] =
  for entry in ls.outputs:
    var output = entry
    if output.width <= 0 or output.height <= 0:
      (output.width, output.height) = (output.modeW div output.scale, output.modeH div output.scale)
      if (output.transform and 1) != 0: swap(output.width, output.height)
    if output.name.len > 0 and output.width > 0 and output.height > 0:
      result.add output

proc ignorePointer*(ls: LayerShell; surface: ptr WlProxy): bool =
  when defined(linux):
    if ls.compositor == nil or surface == nil: return false
    let region = marshalConstructor(ls.compositor, 1, addr regionIface, [argNewId()])
    if region == nil: return false
    marshal(surface, 5, [argObject(region)])
    marshal(region, 0, [])
    destroyProxy(region)
    result = true

proc setLayerOutput*(ls: LayerShell; name: string): bool =
  ## False just means the name is unknown yet; attach still proceeds.
  ls.wantOutput = name
  if name.len == 0: return true
  for entry in ls.outputs:
    if entry.name == name: return true
  false

proc attachLayer*(ls: LayerShell; display: ptr WlDisplay;
                  surface: ptr WlProxy; cfg: LayerConfig;
                  placement: ptr LayerPlacement = nil): bool =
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
    if placement != nil and output == nil: return false
    ls.surface = surface
    let (w, h) = if placement == nil: requestSize(cfg)
                 else: (placement.width, placement.height)
    let excl = if placement != nil: -1'i32
               elif cfg.exclusive < 0: cfg.thickness else: cfg.exclusive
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
    if placement != nil:
      anchor = AnchorTop or AnchorLeft
      (mt, mr, mb, ml) = (placement.y, 0'i32, 0'i32, placement.x)
    layerSurfaceSetAnchor(ls.layer, uint32(anchor))
    layerSurfaceSetSize(ls.layer, uint32(w), uint32(h))
    layerSurfaceSetExclusiveZone(ls.layer, excl)
    layerSurfaceSetMargin(ls.layer, mt, mr, mb, ml)
    var kb = uint32(ord(cfg.keyboard))
    if kb == 2 and ls.shellVersion < 4: kb = if placement == nil: 0 else: 1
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

proc commitLayer*(ls: LayerShell) =
  surfaceCommit(ls.surface)
  discard flushDisplay(ls.display)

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
    releaseOutput(entry)
  ls.outputs.setLen(0)
  if ls.outputManager != nil:
    marshal(ls.outputManager, 0, [])
    destroyProxy(ls.outputManager)
    ls.outputManager = nil
  if ls.shell != nil:
    layerShellDestroy(ls.shell)
    ls.shell = nil
  if ls.registry != nil:
    destroyProxy(ls.registry)
    ls.registry = nil
  if ls.compositor != nil:
    destroyProxy(ls.compositor)
    ls.compositor = nil
