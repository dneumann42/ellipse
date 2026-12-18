## Manage/render are double-buffered: onManage/onRender run inside their
## sequence, the only legal moment for their requests. Key presses land
## just before manage_start: pendingBinding names it, beforeManage first.

import std/[os, sequtils]
import ../wayland/client
import ./protocol/riverWindowManagement
import ./protocol/riverXkbBindings
import ./protocol/riverLayerShell
export client, riverWindowManagement, riverXkbBindings, riverLayerShell

type
  WindowHolder = ref object
    wm: RiverWM
    window: RiverWindow
    listener: riverWindowManagement.RiverWindowV1Listener

  OutputHolder = ref object
    wm: RiverWM
    output: RiverOutput
    listener: riverWindowManagement.RiverOutputV1Listener

  SeatHolder = ref object
    wm: RiverWM
    seat: RiverSeat
    listener: riverWindowManagement.RiverSeatV1Listener

  BindingHolder = ref object
    wm: RiverWM
    binding: RiverKeyBinding
    listener: riverXkbBindings.RiverXkbBindingV1Listener

  LsOutputHolder = ref object
    wm: RiverWM
    output: RiverOutput
    listener: riverLayerShell.RiverLayerShellOutputV1Listener

  LsSeatHolder = ref object
    wm: RiverWM
    seat: RiverSeat
    listener: riverLayerShell.RiverLayerShellSeatV1Listener

  RiverWindow* = ref object
    proxy*: ptr WlProxy
    node*: ptr WlProxy
    appId*: string
    title*: string
    identifier*: string
    parent*: RiverWindow
    width*, height*: cint
    minWidth*, minHeight*, maxWidth*, maxHeight*: cint
    hasDimensions*: bool
    closed*: bool
    destroyed*: bool
    decorationHint*: uint32
    maximized*: bool
    fullscreen*: bool
    fullscreenRequested*: bool
    pid*: cint
    holder: WindowHolder

  RiverOutput* = ref object
    proxy*: ptr WlProxy
    wlName*: uint32
    wlOutput*: ptr WlProxy
    name*: string
    x*, y*, width*, height*: cint
    nonExX*, nonExY*, nonExWidth*, nonExHeight*: cint
    hasNonExclusive*: bool
    removed*: bool
    holder: OutputHolder
    lsHolder: LsOutputHolder
    lsProxy*: ptr WlProxy

  RiverSeat* = ref object
    proxy*: ptr WlProxy
    wlName*: uint32
    wlSeat*: ptr WlProxy
    hasKeyboard*: bool
    pointerX*, pointerY*: cint
    removed*: bool
    holder: SeatHolder
    lsHolder: LsSeatHolder

  RiverShellSurface* = ref object
    proxy*: ptr WlProxy
    node*: ptr WlProxy

  RiverKeyBinding* = ref object
    proxy*: ptr WlProxy
    seat*: RiverSeat
    keysym*: uint32
    modifiers*: uint32
    actionId*: int
    param*: int
    enabled*: bool
    holder: BindingHolder

  RiverWM* = ref object
    display*: ptr WlDisplay
    registry*: ptr WlProxy
    manager*: ptr WlProxy
    xkbManager*: ptr WlProxy
    layerShellManager*: ptr WlProxy
    layerShellDefaultSet*: bool
    layerFocus*: string
    windows*: seq[RiverWindow]
    outputs*: seq[RiverOutput]
    seats*: seq[RiverSeat]
    shellSurfaces*: seq[RiverShellSurface]
    bindings*: seq[RiverKeyBinding]
    focusedWindow*: RiverWindow
    pendingBinding*: RiverKeyBinding
    releasedBinding*: RiverKeyBinding
    interactedWindow*: RiverWindow
    pointerWindow*: RiverWindow
    available*: bool
    finished*: bool
    debug*: bool
    inManage*: bool
    inRender*: bool
    manageDirtyPending: bool
    beforeManage*: proc(wm: RiverWM) {.closure.}
    onManage*: proc(wm: RiverWM) {.closure.}
    onRender*: proc(wm: RiverWM) {.closure.}
    registryListener: WlRegistryListener
    managerListener: riverWindowManagement.RiverWindowManagerV1Listener
    wlOutputListener: WlOutputListener
    wlSeatListener: WlSeatListener
    wlOutputCache: seq[tuple[name: uint32, proxy: ptr WlProxy, outName: string]]
    wlSeatCache: seq[tuple[name: uint32, proxy: ptr WlProxy]]

proc logRiver(wm: RiverWM; msg: string) =
  if wm != nil and wm.debug:
    stderr.writeLine("river: " & msg)

proc findRiverWindow(wm: RiverWM; proxy: ptr WlProxy): RiverWindow =
  for w in wm.windows:
    if w.proxy == proxy: return w
  nil

proc findRiverOutput(wm: RiverWM; proxy: ptr WlProxy): RiverOutput =
  for o in wm.outputs:
    if o.proxy == proxy: return o
  nil

proc findRiverSeat(wm: RiverWM; proxy: ptr WlProxy): RiverSeat =
  for s in wm.seats:
    if s.proxy == proxy: return s
  nil

proc holderOf(data: pointer): WindowHolder {.inline.} =
  cast[WindowHolder](data)

proc winClosed(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  let h = holderOf(data)
  if h != nil and h.window != nil:
    h.window.closed = true
    h.wm.logRiver("window closed " & h.window.appId)

proc winDimensionsHint(data: pointer; proxy: ptr WlProxy; minWidth: cint;
                       minHeight: cint; maxWidth: cint; maxHeight: cint) {.cdecl.} =
  let h = holderOf(data)
  if h != nil and h.window != nil:
    h.window.minWidth = minWidth
    h.window.minHeight = minHeight
    h.window.maxWidth = maxWidth
    h.window.maxHeight = maxHeight

proc winDimensions(data: pointer; proxy: ptr WlProxy; width: cint;
                   height: cint) {.cdecl.} =
  let h = holderOf(data)
  if h != nil and h.window != nil:
    h.window.width = width
    h.window.height = height
    h.window.hasDimensions = true

proc winAppId(data: pointer; proxy: ptr WlProxy; appId: cstring) {.cdecl.} =
  let h = holderOf(data)
  if h != nil and h.window != nil:
    h.window.appId = if appId == nil: "" else: $appId

proc winTitle(data: pointer; proxy: ptr WlProxy; title: cstring) {.cdecl.} =
  let h = holderOf(data)
  if h != nil and h.window != nil:
    h.window.title = if title == nil: "" else: $title

proc winParent(data: pointer; proxy: ptr WlProxy; parent: ptr WlProxy) {.cdecl.} =
  let h = holderOf(data)
  if h != nil and h.window != nil:
    h.window.parent = h.wm.findRiverWindow(parent)

proc winDecorationHint(data: pointer; proxy: ptr WlProxy; hint: uint32) {.cdecl.} =
  let h = holderOf(data)
  if h != nil and h.window != nil: h.window.decorationHint = hint

proc winNoop0(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  discard (data, proxy)

proc winNoopSeat(data: pointer; proxy: ptr WlProxy; seat: ptr WlProxy) {.cdecl.} =
  discard (data, proxy, seat)

proc winNoopSeatEdges(data: pointer; proxy: ptr WlProxy; seat: ptr WlProxy;
                      edges: uint32) {.cdecl.} =
  discard (data, proxy, seat, edges)

proc winNoopXY(data: pointer; proxy: ptr WlProxy; x: cint; y: cint) {.cdecl.} =
  discard (data, proxy, x, y)

proc winMaxRequest(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  let h = holderOf(data)
  if h != nil and h.window != nil: h.window.maximized = true

proc winUnmaxRequest(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  let h = holderOf(data)
  if h != nil and h.window != nil: h.window.maximized = false

proc winFullscreenRequest(data: pointer; proxy: ptr WlProxy;
                          output: ptr WlProxy) {.cdecl.} =
  let h = holderOf(data)
  if h != nil and h.window != nil:
    h.window.fullscreenRequested = true
    h.window.fullscreen = true

proc winExitFullscreenRequest(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  let h = holderOf(data)
  if h != nil and h.window != nil:
    h.window.fullscreenRequested = false
    h.window.fullscreen = false

proc winPid(data: pointer; proxy: ptr WlProxy; pid: cint) {.cdecl.} =
  let h = holderOf(data)
  if h != nil and h.window != nil: h.window.pid = pid

proc winHint(data: pointer; proxy: ptr WlProxy; hint: uint32) {.cdecl.} =
  discard (data, proxy, hint)

proc winIdentifier(data: pointer; proxy: ptr WlProxy;
                   identifier: cstring) {.cdecl.} =
  let h = holderOf(data)
  if h != nil and h.window != nil:
    h.window.identifier = if identifier == nil: "" else: $identifier

proc winNoopCount(data: pointer; proxy: ptr WlProxy; count: uint32) {.cdecl.} =
  discard (data, proxy, count)

proc winTouchMove(data: pointer; proxy: ptr WlProxy; seat: ptr WlProxy;
                  touchPoint: cint) {.cdecl.} =
  discard (data, proxy, seat, touchPoint)

proc winTouchResize(data: pointer; proxy: ptr WlProxy; seat: ptr WlProxy;
                    touchPoint: cint; edges: uint32) {.cdecl.} =
  discard (data, proxy, seat, touchPoint, edges)

proc makeWindowListener(h: WindowHolder) =
  h.listener = riverWindowManagement.RiverWindowV1Listener(
    closed: winClosed, dimensionsHint: winDimensionsHint,
    dimensions: winDimensions, appId: winAppId, title: winTitle,
    parent: winParent, decorationHint: winDecorationHint,
    pointerMoveRequested: winNoopSeat,
    pointerResizeRequested: winNoopSeatEdges,
    showWindowMenuRequested: winNoopXY,
    maximizeRequested: winMaxRequest, unmaximizeRequested: winUnmaxRequest,
    fullscreenRequested: winFullscreenRequest,
    exitFullscreenRequested: winExitFullscreenRequest,
    minimizeRequested: winNoop0, unreliablePid: winPid,
    presentationHint: winHint, identifier: winIdentifier,
    captureSessions: winNoopCount, touchMoveRequested: winTouchMove,
    touchResizeRequested: winTouchResize)

proc outRemoved(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  let h = cast[OutputHolder](data)
  if h != nil and h.output != nil: h.output.removed = true

proc outWlOutput(data: pointer; proxy: ptr WlProxy; name: uint32) {.cdecl.} =
  let h = cast[OutputHolder](data)
  if h == nil or h.output == nil: return
  h.output.wlName = name
  for entry in h.wm.wlOutputCache:
    if entry.name == name:
      h.output.wlOutput = entry.proxy
      h.output.name = entry.outName
      break

proc outPosition(data: pointer; proxy: ptr WlProxy; x: cint; y: cint) {.cdecl.} =
  let h = cast[OutputHolder](data)
  if h != nil and h.output != nil:
    h.output.x = x
    h.output.y = y

proc outDimensions(data: pointer; proxy: ptr WlProxy; width: cint;
                   height: cint) {.cdecl.} =
  let h = cast[OutputHolder](data)
  if h != nil and h.output != nil:
    h.output.width = width
    h.output.height = height
    h.wm.logRiver("output " & h.output.name & " " & $width & "x" & $height)

proc outNoopCount(data: pointer; proxy: ptr WlProxy; count: uint32) {.cdecl.} =
  discard (data, proxy, count)

proc makeOutputListener(h: OutputHolder) =
  h.listener = riverWindowManagement.RiverOutputV1Listener(
    removed: outRemoved, wlOutput: outWlOutput, position: outPosition,
    dimensions: outDimensions, captureSessions: outNoopCount)

proc seatRemoved(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  let h = cast[SeatHolder](data)
  if h != nil and h.seat != nil: h.seat.removed = true

proc seatWlSeat(data: pointer; proxy: ptr WlProxy; name: uint32) {.cdecl.} =
  let h = cast[SeatHolder](data)
  if h == nil or h.seat == nil: return
  h.seat.wlName = name
  for entry in h.wm.wlSeatCache:
    if entry.name == name:
      h.seat.wlSeat = entry.proxy
      break

proc seatPointerEnter(data: pointer; proxy: ptr WlProxy;
                      window: ptr WlProxy) {.cdecl.} =
  let h = cast[SeatHolder](data)
  if h != nil:
    h.wm.pointerWindow = h.wm.findRiverWindow(window)

proc seatPointerLeave(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  let h = cast[SeatHolder](data)
  if h != nil: h.wm.pointerWindow = nil

proc seatWindowInteraction(data: pointer; proxy: ptr WlProxy;
                           window: ptr WlProxy) {.cdecl.} =
  let h = cast[SeatHolder](data)
  if h != nil:
    h.wm.interactedWindow = h.wm.findRiverWindow(window)

proc seatShellInteraction(data: pointer; proxy: ptr WlProxy;
                          shellSurface: ptr WlProxy) {.cdecl.} =
  discard (data, proxy, shellSurface)

proc seatOpDelta(data: pointer; proxy: ptr WlProxy; dx: cint; dy: cint) {.cdecl.} =
  discard (data, proxy, dx, dy)

proc seatNoop(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  discard (data, proxy)

proc seatPointerPosition(data: pointer; proxy: ptr WlProxy; x: cint;
                         y: cint) {.cdecl.} =
  let h = cast[SeatHolder](data)
  if h != nil and h.seat != nil:
    h.seat.pointerX = x
    h.seat.pointerY = y

proc seatTouchDelta(data: pointer; proxy: ptr WlProxy; touchPoint: cint;
                    dx: cint; dy: cint) {.cdecl.} =
  discard (data, proxy, touchPoint, dx, dy)

proc seatTouchPoint(data: pointer; proxy: ptr WlProxy; touchPoint: cint) {.cdecl.} =
  discard (data, proxy, touchPoint)

proc makeSeatListener(h: SeatHolder) =
  h.listener = riverWindowManagement.RiverSeatV1Listener(
    removed: seatRemoved, wlSeat: seatWlSeat,
    pointerEnter: seatPointerEnter, pointerLeave: seatPointerLeave,
    windowInteraction: seatWindowInteraction,
    shellSurfaceInteraction: seatShellInteraction, opDelta: seatOpDelta,
    opRelease: seatNoop, pointerPosition: seatPointerPosition,
    opDeltaTouch: seatTouchDelta, opReleaseTouch: seatTouchPoint,
    opCancelTouch: seatTouchPoint)

proc mgrUnavailable(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  let wm = cast[RiverWM](data)
  if wm != nil: wm.available = false

proc mgrFinished(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  let wm = cast[RiverWM](data)
  if wm != nil: wm.finished = true

proc mgrManageStart(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  let wm = cast[RiverWM](data)
  if wm == nil: return
  wm.inManage = true
  if wm.beforeManage != nil: wm.beforeManage(wm)
  if wm.onManage != nil: wm.onManage(wm)
  riverWindowManagement.riverWindowManagerV1ManageFinish(proxy)
  discard flushDisplay(wm.display)
  wm.inManage = false
  wm.pendingBinding = nil
  wm.releasedBinding = nil
  wm.interactedWindow = nil
  if wm.manageDirtyPending:
    wm.manageDirtyPending = false
    riverWindowManagement.riverWindowManagerV1ManageDirty(proxy)
    discard flushDisplay(wm.display)

proc mgrRenderStart(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  let wm = cast[RiverWM](data)
  if wm == nil: return
  wm.inRender = true
  if wm.onRender != nil: wm.onRender(wm)
  riverWindowManagement.riverWindowManagerV1RenderFinish(proxy)
  discard flushDisplay(wm.display)
  wm.inRender = false

proc mgrNoop(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  discard (data, proxy)

proc mgrWindow(data: pointer; proxy: ptr WlProxy; id: ptr WlProxy) {.cdecl.} =
  let wm = cast[RiverWM](data)
  if wm == nil or id == nil: return
  let window = RiverWindow(proxy: id)
  let holder = WindowHolder(wm: wm, window: window)
  makeWindowListener(holder)
  window.holder = holder
  discard addListener(id, unsafeAddr holder.listener, cast[pointer](holder))
  wm.windows.add(window)
  wm.logRiver("new window")

proc lsNonExclusiveArea(data: pointer; proxy: ptr WlProxy; x: cint; y: cint;
                          width: cint; height: cint) {.cdecl.} =
  let h = cast[LsOutputHolder](data)
  if h != nil and h.output != nil:
    h.output.nonExX = x
    h.output.nonExY = y
    h.output.nonExWidth = width
    h.output.nonExHeight = height
    h.output.hasNonExclusive = true
    h.wm.logRiver("output non-exclusive area " & $x & "," & $y & " " &
                  $width & "x" & $height)

proc lsSeatFocusExclusive(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  let h = cast[LsSeatHolder](data)
  if h != nil: h.wm.layerFocus = "exclusive"

proc lsSeatFocusNonExclusive(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  let h = cast[LsSeatHolder](data)
  if h != nil: h.wm.layerFocus = "non-exclusive"

proc lsSeatFocusNone(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  let h = cast[LsSeatHolder](data)
  if h != nil: h.wm.layerFocus = "none"

proc ensureLayerShellOutput(wm: RiverWM; output: RiverOutput) =
  ## River ignores layer-shell unless WM binds per-output objects;
  ## first output becomes the default for null-output surfaces.
  if wm == nil or output == nil or wm.layerShellManager == nil: return
  if output.lsHolder != nil: return
  let proxy = riverLayerShell.riverLayerShellV1GetOutput(
    wm.layerShellManager, output.proxy)
  if proxy == nil: return
  let holder = LsOutputHolder(wm: wm, output: output)
  holder.listener = riverLayerShell.RiverLayerShellOutputV1Listener(
    nonExclusiveArea: lsNonExclusiveArea)
  output.lsHolder = holder
  discard addListener(proxy, unsafeAddr holder.listener,
                      cast[pointer](holder))
  output.lsProxy = proxy
  if not wm.layerShellDefaultSet:
    wm.layerShellDefaultSet = true
    wm.logRiver("setting default layer-shell output")
    riverLayerShell.riverLayerShellOutputV1SetDefault(proxy)

proc ensureLayerShellSeat(wm: RiverWM; seat: RiverSeat) =
  if wm == nil or seat == nil or wm.layerShellManager == nil: return
  if seat.lsHolder != nil: return
  let proxy = riverLayerShell.riverLayerShellV1GetSeat(
    wm.layerShellManager, seat.proxy)
  if proxy == nil: return
  let holder = LsSeatHolder(wm: wm, seat: seat)
  holder.listener = riverLayerShell.RiverLayerShellSeatV1Listener(
    focusExclusive: lsSeatFocusExclusive,
    focusNonExclusive: lsSeatFocusNonExclusive, focusNone: lsSeatFocusNone)
  seat.lsHolder = holder
  discard addListener(proxy, unsafeAddr holder.listener,
                      cast[pointer](holder))

proc mgrOutput(data: pointer; proxy: ptr WlProxy; id: ptr WlProxy) {.cdecl.} =
  let wm = cast[RiverWM](data)
  if wm == nil or id == nil: return
  let output = RiverOutput(proxy: id)
  let holder = OutputHolder(wm: wm, output: output)
  makeOutputListener(holder)
  output.holder = holder
  discard addListener(id, unsafeAddr holder.listener, cast[pointer](holder))
  wm.outputs.add(output)
  wm.logRiver("new output")
  ensureLayerShellOutput(wm, output)

proc mgrSeat(data: pointer; proxy: ptr WlProxy; id: ptr WlProxy) {.cdecl.} =
  let wm = cast[RiverWM](data)
  if wm == nil or id == nil: return
  let seat = RiverSeat(proxy: id)
  let holder = SeatHolder(wm: wm, seat: seat)
  makeSeatListener(holder)
  seat.holder = holder
  discard addListener(id, unsafeAddr holder.listener, cast[pointer](holder))
  wm.seats.add(seat)
  wm.logRiver("new seat")
  ensureLayerShellSeat(wm, seat)

proc makeManagerListener(wm: RiverWM) =
  wm.managerListener = riverWindowManagement.RiverWindowManagerV1Listener(
    unavailable: mgrUnavailable, finished: mgrFinished,
    manageStart: mgrManageStart, renderStart: mgrRenderStart,
    sessionLocked: mgrNoop, sessionUnlocked: mgrNoop, window: mgrWindow,
    output: mgrOutput, seat: mgrSeat)

proc wlOutName(data: pointer; output: ptr WlProxy; name: cstring) {.cdecl.} =
  let wm = cast[RiverWM](data)
  if wm == nil or name == nil: return
  for entry in wm.wlOutputCache.mitems:
    if entry.proxy == output:
      entry.outName = $name
      break
  for o in wm.outputs:
    if o.wlOutput == output:
      o.name = $name

proc wlOutNoop(data: pointer; output: ptr WlProxy) {.cdecl.} =
  discard (data, output)

proc wlOutGeom(data: pointer; output: ptr WlProxy; x: cint; y: cint;
               physW: cint; physH: cint; subpixel: cint; make: cstring;
               model: cstring; transform: cint) {.cdecl.} =
  discard (data, output, x, y, physW, physH, subpixel, make, model, transform)

proc wlOutMode(data: pointer; output: ptr WlProxy; flags: uint32; w: cint;
               h: cint; refresh: cint) {.cdecl.} =
  discard (data, output, flags, w, h, refresh)

proc wlOutScale(data: pointer; output: ptr WlProxy; factor: cint) {.cdecl.} =
  discard (data, output, factor)

proc wlOutDesc(data: pointer; output: ptr WlProxy;
               description: cstring) {.cdecl.} =
  discard (data, output, description)

proc wlSeatCaps(data: pointer; seat: ptr WlProxy; caps: uint32) {.cdecl.} =
  discard (data, seat, caps)

proc wlSeatName(data: pointer; seat: ptr WlProxy; name: cstring) {.cdecl.} =
  discard (data, seat, name)

proc makeWlListeners(wm: RiverWM) =
  wm.wlOutputListener = WlOutputListener(
    geometry: wlOutGeom, mode: wlOutMode, done: wlOutNoop,
    scale: wlOutScale, name: wlOutName, description: wlOutDesc)
  wm.wlSeatListener = WlSeatListener(capabilities: wlSeatCaps, name: wlSeatName)

proc onGlobal(data: pointer; registry: ptr WlProxy; name: uint32;
              iface: cstring; version: uint32) {.cdecl.} =
  let wm = cast[RiverWM](data)
  if wm == nil or iface == nil: return
  let ifName = $iface
  if ifName == "river_window_manager_v1" and wm.manager == nil:
    riverWindowManagement.ensureTables()
    let v = min(version, 6'u32)
    wm.manager = bindGlobal(registry, name,
      addr riverWindowManagement.riverWindowManagerV1Interface, v)
    if wm.manager != nil:
      wm.available = true
      makeManagerListener(wm)
      discard addListener(wm.manager, unsafeAddr wm.managerListener,
                          cast[pointer](wm))
  elif ifName == "river_xkb_bindings_v1" and wm.xkbManager == nil:
    riverXkbBindings.ensureTables()
    let v = min(version, 3'u32)
    wm.xkbManager = bindGlobal(registry, name,
      addr riverXkbBindings.riverXkbBindingsV1Interface, v)
  elif ifName == "river_layer_shell_v1" and wm.layerShellManager == nil:
    riverLayerShell.ensureTables()
    let v = min(version, 1'u32)
    wm.layerShellManager = bindGlobal(registry, name,
      addr riverLayerShell.riverLayerShellV1Interface, v)
    wm.logRiver("bound river_layer_shell_v1")
    if wm.layerShellManager != nil:
      for o in wm.outputs: ensureLayerShellOutput(wm, o)
      for s in wm.seats: ensureLayerShellSeat(wm, s)
  elif ifName == "wl_output":
    ensureCoreTables()
    let v = min(version, 4'u32)
    let proxy = bindGlobal(registry, name, addr wlOutputInterface, v)
    if proxy != nil:
      discard addListener(proxy, unsafeAddr wm.wlOutputListener,
                          cast[pointer](wm))
      wm.wlOutputCache.add (name: name, proxy: proxy, outName: "")
  elif ifName == "wl_seat":
    ensureCoreTables()
    let v = min(version, 5'u32)
    let proxy = bindGlobal(registry, name, addr wlSeatInterface, v)
    if proxy != nil:
      discard addListener(proxy, unsafeAddr wm.wlSeatListener,
                          cast[pointer](wm))
      wm.wlSeatCache.add (name: name, proxy: proxy)

proc onGlobalRemove(data: pointer; registry: ptr WlProxy; name: uint32) {.cdecl.} =
  discard (data, registry, name)

proc bindPressed(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  let h = cast[BindingHolder](data)
  if h != nil and h.binding != nil:
    h.wm.pendingBinding = h.binding
    h.wm.logRiver("key binding pressed action=" & $h.binding.actionId)

proc bindReleased(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  let h = cast[BindingHolder](data)
  if h != nil and h.binding != nil:
    h.wm.releasedBinding = h.binding

proc bindStopRepeat(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  discard (data, proxy)

proc makeBindingListener(h: BindingHolder) =
  h.listener = riverXkbBindings.RiverXkbBindingV1Listener(
    pressed: bindPressed, released: bindReleased,
    stopRepeat: bindStopRepeat)

proc connectRiverWM*(name: string = ""): RiverWM =
  ## Nil if river isn't the compositor, or offers no manager.
  riverWindowManagement.ensureTables()
  riverXkbBindings.ensureTables()
  riverLayerShell.ensureTables()
  ensureCoreTables()
  var wm = RiverWM(available: false)
  wm.debug = getEnv("ELLIPSE_RIVER_DEBUG").len > 0 or
    getEnv("ELLWM_DEBUG").len > 0
  wm.display = displayConnect(name)
  if wm.display == nil: return nil
  wm.registry = displayRegistry(wm.display)
  if wm.registry == nil: return nil
  makeWlListeners(wm)
  wm.registryListener = WlRegistryListener(global: onGlobal,
                                           globalRemove: onGlobalRemove)
  if not addListener(wm.registry, unsafeAddr wm.registryListener,
                     cast[pointer](wm)):
    return nil
  discard displayRoundtrip(wm.display)
  if wm.manager == nil:
    displayDisconnect(wm.display)
    return nil
  result = wm

proc riverFd*(wm: RiverWM): cint =
  if wm == nil: -1 else: displayFd(wm.display)

type
  PollFdC = object
    fd: cint
    events: int16
    revents: int16

proc cPoll(fds: ptr PollFdC; nfds: culong; timeout: cint): cint {.
  importc: "poll", header: "<poll.h>".}

proc dispatchRiverPending*(wm: RiverWM): int =
  ## Must readEvents too: dispatch alone leaves bytes on the socket,
  ## fd readable forever (fdwatch wake storm).
  if wm == nil or wm.display == nil: return 0
  var total = 0
  for iter in 0 ..< 1000:
    discard iter
    let dispatched = dispatchPending(wm.display)
    if dispatched < 0: break
    total += dispatched
    if not prepareRead(wm.display):
      continue
    var pfd = PollFdC(fd: displayFd(wm.display), events: 1'i16)
    let ready = cPoll(addr pfd, 1, 0)
    if ready > 0 and (pfd.revents and 1'i16) != 0:
      discard readEvents(wm.display)
    else:
      cancelRead(wm.display)
      break
  discard flushDisplay(wm.display)
  result = total

proc pumpRiver*(wm: RiverWM; timeoutMs: int = 100): int =
  ## Blocking convenience; GUI apps: watch riverFd + dispatchRiverPending.
  if wm == nil or wm.display == nil: return 0
  var pfd = PollFdC(fd: displayFd(wm.display), events: 1'i16)
  discard cPoll(addr pfd, 1, cint(timeoutMs))
  result = dispatchRiverPending(wm)

proc requestManage*(wm: RiverWM) =
  ## Safe anytime; inside a sequence it's deferred to the next one.
  if wm == nil or wm.manager == nil: return
  if wm.inManage or wm.inRender:
    wm.manageDirtyPending = true
    return
  riverWindowManagement.riverWindowManagerV1ManageDirty(wm.manager)
  discard flushDisplay(wm.display)

proc ensureNode*(window: RiverWindow): ptr WlProxy =
  if window == nil or window.proxy == nil: return nil
  if window.node == nil:
    window.node = riverWindowManagement.riverWindowV1GetNode(window.proxy)
  window.node

proc proposeDimensions*(window: RiverWindow; width: cint; height: cint) =
  if window != nil:
    riverWindowManagement.riverWindowV1ProposeDimensions(window.proxy, width, height)

proc hideRiverWindow*(window: RiverWindow) =
  if window != nil: riverWindowManagement.riverWindowV1Hide(window.proxy)

proc showRiverWindow*(window: RiverWindow) =
  if window != nil: riverWindowManagement.riverWindowV1Show(window.proxy)

proc closeRiverWindow*(window: RiverWindow) =
  if window != nil: riverWindowManagement.riverWindowV1Close(window.proxy)

proc setWindowTiled*(window: RiverWindow; edges: uint32) =
  if window != nil: riverWindowManagement.riverWindowV1SetTiled(window.proxy, edges)

proc setWindowBorders*(window: RiverWindow; edges: uint32; width: cint;
                       r: uint32; g: uint32; b: uint32; a: uint32) =
  if window != nil:
    riverWindowManagement.riverWindowV1SetBorders(window.proxy, edges, width, r, g, b, a)

proc informFullscreen*(window: RiverWindow) =
  if window != nil: riverWindowManagement.riverWindowV1InformFullscreen(window.proxy)

proc informNotFullscreen*(window: RiverWindow) =
  if window != nil: riverWindowManagement.riverWindowV1InformNotFullscreen(window.proxy)

proc destroyRiverWindow*(window: RiverWindow) =
  if window != nil and not window.destroyed and window.proxy != nil:
    window.destroyed = true
    riverWindowManagement.riverWindowV1Destroy(window.proxy)
    window.proxy = nil
    window.node = nil

proc setNodePosition*(window: RiverWindow; x: cint; y: cint) =
  if window != nil:
    let node = ensureNode(window)
    if node != nil: riverWindowManagement.riverNodeV1SetPosition(node, x, y)

proc placeWindowAbove*(window: RiverWindow; other: RiverWindow) =
  if window != nil and other != nil:
    let node = ensureNode(window)
    let otherNode = ensureNode(other)
    if node != nil and otherNode != nil:
      riverWindowManagement.riverNodeV1PlaceAbove(node, otherNode)

proc placeWindowBelow*(window: RiverWindow; other: RiverWindow) =
  if window != nil and other != nil:
    let node = ensureNode(window)
    let otherNode = ensureNode(other)
    if node != nil and otherNode != nil:
      riverWindowManagement.riverNodeV1PlaceBelow(node, otherNode)

proc focusRiverWindow*(wm: RiverWM; window: RiverWindow) =
  ## Manage-state only: call in onManage/beforeManage.
  if wm == nil: return
  wm.focusedWindow = window
  if wm.seats.len == 0: return
  let seat = wm.seats[0]
  if window == nil:
    riverWindowManagement.riverSeatV1ClearFocus(seat.proxy)
  else:
    riverWindowManagement.riverSeatV1FocusWindow(seat.proxy, window.proxy)

proc registerKeyBinding*(wm: RiverWM; seat: RiverSeat; keysym: uint32;
 modifiers: uint32; actionId: int; param: int = 0): RiverKeyBinding =
  ## Object created lazily by enableBindings; press arrives as
  ## pendingBinding just before the next manage_start.
  result = RiverKeyBinding(seat: seat, keysym: keysym, modifiers: modifiers,
                           actionId: actionId, param: param)
  wm.bindings.add(result)

proc enableBindings*(wm: RiverWM) =
  ## Call inside a manage sequence.
  if wm == nil: return
  if wm.xkbManager == nil:
    wm.logRiver("enableBindings: no xkb bindings manager yet")
    return
  for binding in wm.bindings:
    if binding.proxy == nil:
      if binding.seat == nil or binding.seat.proxy == nil: continue
      binding.proxy = riverXkbBindings.riverXkbBindingsV1GetXkbBinding(
        wm.xkbManager, binding.seat.proxy, binding.keysym, binding.modifiers)
      if binding.proxy != nil:
        let holder = BindingHolder(wm: wm, binding: binding)
        makeBindingListener(holder)
        binding.holder = holder
        discard addListener(binding.proxy, unsafeAddr holder.listener,
                            cast[pointer](holder))
    if binding.proxy != nil and not binding.enabled:
      riverXkbBindings.riverXkbBindingV1Enable(binding.proxy)
      binding.enabled = true
      wm.logRiver("enabled binding keysym=" & $binding.keysym &
                    " modifiers=" & $binding.modifiers &
                    " action=" & $binding.actionId)

proc createShellSurface*(wm: RiverWM; surface: ptr WlProxy): RiverShellSurface =
  ## Manage-state request.
  if wm == nil or wm.manager == nil or surface == nil: return nil
  result = RiverShellSurface(
    proxy: riverWindowManagement.riverWindowManagerV1GetShellSurface(wm.manager, surface))
  if result.proxy != nil:
    wm.shellSurfaces.add(result)

proc disconnectRiver*(wm: RiverWM) =
  if wm == nil: return
  if wm.manager != nil:
    riverWindowManagement.riverWindowManagerV1Destroy(wm.manager)
    wm.manager = nil
  if wm.registry != nil:
    destroyProxy(wm.registry)
    wm.registry = nil
  if wm.display != nil:
    discard flushDisplay(wm.display)
    displayDisconnect(wm.display)
    wm.display = nil
