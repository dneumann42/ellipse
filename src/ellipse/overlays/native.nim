import std/math
import sdl3
import ../platform/layershell
import ./types

when defined(linux):
  import ../platform/wayland/[foreignParent, swayGeometry]
  import std/os

when defined(windows):
  import std/widestrs

  type
    MonitorInfo {.importc: "MONITORINFOEXW", header: "<windows.h>", bycopy.} = object
      size {.importc: "cbSize".}: uint32
      bounds {.importc: "rcMonitor".}: tuple[left, top, right, bottom: int32]
      work {.importc: "rcWork".}: tuple[left, top, right, bottom: int32]
      flags {.importc: "dwFlags".}: uint32
      device {.importc: "szDevice".}: array[32, Utf16Char]

  proc getMonitorInfo(handle: pointer; info: ptr MonitorInfo): cint {.
    importc: "ellipseOverlayMonitorInfo", nodecl.}

  proc monitorId(display: DisplayID): string =
    var info: MonitorInfo
    info.size = uint32(sizeof(MonitorInfo))
    let handle = getPointerProperty(getDisplayProperties(display),
      PROP_DISPLAY_WINDOWS_HMONITOR_POINTER, nil)
    if handle != nil and getMonitorInfo(handle, addr info) != 0:
      result = $cast[WideCString](addr info.device[0])

  proc setPassthrough(hwnd: pointer): cint {.
    importc: "ellipseOverlayPassthrough", nodecl.}
  {.emit: """
  #include <windows.h>
  static int ellipseOverlayMonitorInfo(void *monitor, MONITORINFOEXW *info) {
    return GetMonitorInfoW((HMONITOR)monitor, (MONITORINFO *)info);
  }
  static int ellipseOverlayPassthrough(void *window) {
    HWND hwnd = (HWND)window;
    LONG_PTR style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    SetLastError(0);
    if (!SetWindowLongPtrW(hwnd, GWL_EXSTYLE, style | WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_NOACTIVATE)
        && GetLastError() != 0) return 0;
    return SetLayeredWindowAttributes(hwnd, 0, 255, LWA_ALPHA);
  }
  """.}

type
  NativeOverlay* = object
    window*: Window
    layer*: LayerShell
    monitor*: OverlayMonitor
    status*: OverlayStatus
    when defined(linux):
      parentBinding: ptr WlProxy
      swayWindow*: bool  ## modal dialog placed/moved as a regular Sway window
      swayPlaced*: bool  ## verified placement done after first present

when defined(linux):
  proc waylandDisplay(): ptr WlDisplay =
    cast[ptr WlDisplay](getPointerProperty(getGlobalProperties(),
      PROP_GLOBAL_VIDEO_WAYLAND_WL_DISPLAY_POINTER, nil))

proc overlayMonitors*(): seq[OverlayMonitor] =
  ## Call after video initialization. IDs refer to this desktop session.
  ## The display enumeration order is not an identity. On Linux the
  ## enumeration runs on a private Wayland connection, so roundtripping
  ## outputs never dispatches SDL's display queue concurrently with the
  ## GUI event pump thread.
  when defined(windows):
    if getCurrentVideoDriver() == nil or $getCurrentVideoDriver() != "windows": return
    var count: cint
    let displays = getDisplays(count)
    if displays == nil: return
    defer: sdlFree(displays)
    for i in 0 ..< count:
      let display = displays[i]
      let id = monitorId(display)
      var bounds: sdl3.Rect
      if id.len > 0 and getDisplayBounds(display, bounds):
        result.add OverlayMonitor(id: id, name: $getDisplayName(display),
          x: bounds.x, y: bounds.y, width: bounds.w, height: bounds.h,
          scale: getDisplayContentScale(display), units: overlayPhysicalPixels)
  elif defined(linux):
    let ownDisplay = displayConnect()
    let display = if ownDisplay != nil: ownDisplay else: waylandDisplay()
    if display == nil: return
    let layer = newLayerShell()
    defer:
      destroyLayer(layer)
      if ownDisplay != nil: displayDisconnect(ownDisplay)
    if not layer.discoverOutputs(display): return
    var count: cint
    let displays = getDisplays(count)
    defer:
      if displays != nil: sdlFree(displays)
    for output in layer.outputInfo():
      var scale = output.scale.float32
      if displays != nil:
        for i in 0 ..< count:
          var bounds: sdl3.Rect
          if getDisplayBounds(displays[i], bounds) and
              (bounds.x, bounds.y, bounds.w, bounds.h) ==
              (output.x, output.y, output.width, output.height):
            let mode = getDesktopDisplayMode(displays[i])
            if mode != nil and mode.pixel_density > 0: scale = mode.pixel_density
            break
      result.add OverlayMonitor(id: output.name, name: output.description,
        x: output.x, y: output.y, width: output.width, height: output.height,
        scale: scale, units: overlayLogicalCoordinates)

proc selectMonitor*(monitors: openArray[OverlayMonitor]; id: string): OverlayMonitor =
  for monitor in monitors:
    if id.len == 0 or monitor.id == id: return monitor

proc parentMonitor*(monitors: openArray[OverlayMonitor]; window: Window): OverlayMonitor =
  if window == nil: return
  let display = getDisplayForWindow(window)
  when defined(windows):
    let id = monitorId(display)
    if id.len > 0: return selectMonitor(monitors, id)
  elif defined(linux):
    var bounds: sdl3.Rect
    if getDisplayBounds(display, bounds):
      for monitor in monitors:
        if (monitor.x, monitor.y, monitor.width, monitor.height) ==
            (bounds.x, bounds.y, bounds.w, bounds.h):
          return monitor

proc nativeParentHandle*(window: Window): string =
  when defined(linux):
    if window != nil:
      let handle = getStringProperty(getWindowProperties(window),
        PROP_WINDOW_WAYLAND_XDG_TOPLEVEL_EXPORT_HANDLE_STRING, nil)
      if handle != nil: result = $handle

proc overlayFits*(monitor: OverlayMonitor; spec: OverlayWindowSpec): bool =
  spec.x >= 0 and spec.y >= 0 and spec.width > 0 and spec.height > 0 and
    int64(spec.x) + spec.width <= monitor.width and
    int64(spec.y) + spec.height <= monitor.height

proc nativeSize*(monitor: OverlayMonitor; w, h: float32): tuple[w, h: int32] =
  let scale = if monitor.units == overlayPhysicalPixels: max(1, monitor.scale) else: 1'f32
  (int32(ceil(w * scale)), int32(ceil(h * scale)))

proc close*(native: var NativeOverlay) =
  when defined(linux):
    if native.parentBinding != nil:
      marshal(native.parentBinding, 0, [])
      destroyProxy(native.parentBinding)
  if native.layer != nil: destroyLayer(native.layer)
  if native.window != nil: destroyWindow(native.window)
  native = NativeOverlay()

when defined(windows):
  proc positionWindows(window: Window; monitor: OverlayMonitor; spec: OverlayWindowSpec): bool =
    let x = monitor.x + spec.x
    let y = monitor.y + spec.y
    var actualX, actualY: cint
    setWindowPosition(window, x, y) and syncWindow(window) and
      getWindowPosition(window, actualX, actualY) and (actualX, actualY) == (x, y)

when defined(linux):
  proc waylandSurface(window: Window): ptr WlProxy =
    cast[ptr WlProxy](getPointerProperty(getWindowProperties(window),
      PROP_WINDOW_WAYLAND_SURFACE_POINTER, nil))

when defined(linux):
  proc settledSwayGeo(window: Window): SwayGeometry =
    ## Geometry measured through Sway IPC can lag the client's CSD
    ## negotiation by a few ms (a transient titlebar offset appears and
    ## vanishes). Poll until two consecutive reads agree.
    result = swayWindowGeometry(window)
    for _ in 0 ..< 12:
      if result.monitor.len == 0: return
      sleep(30)
      let next = swayWindowGeometry(window)
      if next.monitor.len == 0: return
      if next.x == result.x and next.y == result.y and
          next.width == result.width and next.height == result.height:
        result = next
        return
      result = next

  proc swayPositionWindow*(native: var NativeOverlay; spec: OverlayWindowSpec; verify = true): bool =
    ## Place (and keep placing) this dialog as a regular Sway window:
    ## move by pid, then correct once by the measured content offset
    ## (the move command positions the frame, the spec asks for the
    ## content origin). A regular view stays user-draggable in Sway,
    ## unlike a layer-shell surface.
    let gx = native.monitor.x + spec.x
    let gy = native.monitor.y + spec.y
    let pid = getCurrentProcessId()
    if not swayMoveWindow(pid, gx, gy):
      native.status = OverlayStatus(placement: overlayCompositorPlaced,
        detail: "Sway did not move this dialog to the requested position")
      return true
    if not verify:
      # Pre-commit geometry is provisional (CSD settles on first buffer);
      # the caller re-runs this with verify after presenting frame one.
      native.status = OverlayStatus(placement: overlayCompositorPlaced,
        detail: "Sway places this dialog when it shows")
      return true
    var geo = settledSwayGeo(native.window)
    for _ in 0 ..< 3:
      if geo.monitor.len == 0 or (geo.x == gx and geo.y == gy): break
      discard swayMoveWindow(pid, gx + (gx - geo.x), gy + (gy - geo.y))
      geo = settledSwayGeo(native.window)
    if geo.monitor == native.monitor.id and geo.x == gx and geo.y == gy:
      native.status = OverlayStatus(placement: overlayPositioned)
    elif spec.requireExact:
      native.status = OverlayStatus(placement: overlayFailed,
        detail: "Sway did not place this dialog at the requested position")
      return false
    else:
      native.status = OverlayStatus(placement: overlayCompositorPlaced,
        detail: "Sway placed this dialog near the requested position")
    true

when defined(linux):
  var dragSeat: ptr WlProxy
  var dragPointer: ptr WlProxy
  var dragSerial: uint32
  var dragRegistry: ptr WlProxy
  var dragListener: WlRegistryListener
  var dragPointerListener: array[12, pointer]
  var dragSeatListener: array[4, pointer]
  var dragActive*: bool
  var dragFrameX, dragFrameY: int32
  var dragPid: int

  proc dragDebug(msg: string) =
    try:
      var f = open("/tmp/ellipse-drag-debug.log", fmAppend)
      f.writeLine(msg)
      f.close()
    except CatchableError:
      discard

  var seatIface {.importc: "wl_seat_interface", header: "<wayland-client.h>".}: WlInterface
  var pointerIface {.importc: "wl_pointer_interface", header: "<wayland-client.h>".}: WlInterface

  proc noopDrag(data: pointer) {.cdecl.} =
    discard

  proc onDragButton(data: pointer; pointer: ptr WlProxy; time, button,
                    state, serial: uint32) {.cdecl.} =
    if state == 1:  # wl_pointer button_state.pressed
      dragSerial = serial

  proc onDragSeatCaps(data: pointer; seat: ptr WlProxy; caps: uint32) {.cdecl.} =
    ## wl_seat.capabilities: create the pointer only once the seat
    ## advertises one (get_pointer on a pointer-less seat is a fatal
    ## protocol error on wlroots compositors)
    if (caps and 2'u32) == 0 or dragPointer != nil: return
    dragPointer = marshalConstructor(seat, 0, addr pointerIface, [argNewId()])
    if dragPointer != nil:
      for i in 0 ..< dragPointerListener.len:
        dragPointerListener[i] = cast[pointer](noopDrag)
      cast[ptr UncheckedArray[pointer]](addr dragPointerListener)[3] =
        cast[pointer](onDragButton)  # wl_pointer listener slot: button
      discard addListener(dragPointer, unsafeAddr dragPointerListener[0], nil)

  proc onDragSeatGlobal(data: pointer; registry: ptr WlProxy; name: uint32;
                        iface: cstring; version: uint32) {.cdecl.} =
    if iface == nil or $iface != "wl_seat" or dragSeat != nil: return
    dragSeat = bindGlobal(registry, name, addr seatIface, min(version, 5'u32))
    if dragSeat != nil:
      for i in 0 ..< dragSeatListener.len:
        dragSeatListener[i] = cast[pointer](noopDrag)
      cast[ptr UncheckedArray[pointer]](addr dragSeatListener)[0] =
        cast[pointer](onDragSeatCaps)  # wl_seat listener slot: capabilities
      discard addListener(dragSeat, unsafeAddr dragSeatListener[0], nil)

  proc onDragSeatRemove(data: pointer; registry: ptr WlProxy;
                        name: uint32) {.cdecl.} =
    discard

  proc beginWindowDrag*(native: var NativeOverlay): bool =
    ## Begin moving this window by its title bar. On Sway, follow the
    ## pointer with IPC moves (no serial needed); elsewhere ask the
    ## compositor for an interactive move (xdg_toplevel.move with the
    ## last pointer button serial from our own seat listener).
    if native.window == nil: return false
    let display = waylandDisplay()
    if display == nil: return false
    if swayCompositorAvailable():
      let geo = swayWindowGeometry(native.window)
      dragDebug("dragstart sway geo mon=" & geo.monitor & " frame=" &
        $geo.frameX & "," & $geo.frameY & " content=" & $geo.x & "," & $geo.y)
      if geo.monitor.len > 0:
        dragActive = true
        dragFrameX = geo.frameX
        dragFrameY = geo.frameY
        dragPid = getCurrentProcessId()
        return true
    if dragSeat == nil:
      ## Bind lazily WITHOUT a roundtrip: dispatching SDL's display
      ## outside its event pump can crash the backend (the window
      ## vanished and the pane redocked on drag). The seat global
      ## arrives on the next pump; that first drag attempt no-ops.
      if dragRegistry == nil:
        dragListener = WlRegistryListener(global: onDragSeatGlobal,
          globalRemove: onDragSeatRemove)
        dragRegistry = displayRegistry(display)
        if dragRegistry == nil: return false
        if not addListener(dragRegistry, unsafeAddr dragListener, nil):
          return false
      discard flushDisplay(display)
      return false
    if dragPointer == nil: return false  # seat has no pointer (yet)
    dragDebug("dragstart toplevel seat=" & $cast[int](dragSeat) &
      " pointer=" & $cast[int](dragPointer) & " serial=" & $dragSerial)
    let toplevel = getPointerProperty(getWindowProperties(native.window),
      PROP_WINDOW_WAYLAND_XDG_TOPLEVEL_POINTER, nil)
    if toplevel == nil: return false
    marshal(cast[ptr WlProxy](toplevel), 5,
      [argObject(dragSeat), argUint(dragSerial)])
    discard flushDisplay(display)
    true
proc isDragActive*(): bool = dragActive

proc dragMotion*(dx, dy: float32): bool =
  ## Advance an IPC-follow drag by a pointer delta (helper motion events)
  if not dragActive: return false
  let nx = dragFrameX + int32(round(dx))
  let ny = dragFrameY + int32(round(dy))
  if nx == dragFrameX and ny == dragFrameY: return true
  dragFrameX = nx
  dragFrameY = ny
  discard swayMoveWindow(dragPid, nx, ny)
  true

proc dragEnd*() =
  if dragActive:
    dragDebug("drag end frame=" & $dragFrameX & "," & $dragFrameY)
  dragActive = false

proc updateNativeOverlay*(native: var NativeOverlay; spec: OverlayWindowSpec): bool =
  if not overlayFits(native.monitor, spec):
    native.status = OverlayStatus(placement: overlayFailed, detail: "Overlay is outside the selected monitor")
    return false
  discard setWindowTitle(native.window, spec.title.cstring)
  if native.layer != nil:
    discard requestLayerSize(native.layer, spec.width, spec.height)
    discard remarginLayer(native.layer, spec.y, 0, 0, spec.x)
    discard setWindowSize(native.window, spec.width, spec.height)
    native.layer.commitLayer()
  else:
    when defined(linux):
      if spec.requireExact and not native.swayWindow:
        native.status = OverlayStatus(placement: overlayFailed,
          detail: "The Wayland compositor does not offer exact overlay placement")
        return false
    discard setWindowSize(native.window, spec.width, spec.height)
    when defined(linux):
      if native.swayWindow:
        return swayPositionWindow(native, spec)
    when defined(windows):
      let positioned = positionWindows(native.window, native.monitor, spec)
      native.status = if positioned: OverlayStatus(placement: overlayPositioned)
        else: OverlayStatus(placement: if spec.requireExact: overlayFailed else: overlayCompositorPlaced,
                            detail: "Windows did not apply the requested coordinates")
  native.status.placement != overlayFailed

proc createNativeOverlay*(spec: OverlayWindowSpec): NativeOverlay =
  result.status.placement = overlayFailed
  result.monitor = selectMonitor(overlayMonitors(), spec.monitor)
  if result.monitor.id.len == 0:
    result.status.detail = "Overlay monitor is unavailable"
    return
  if not overlayFits(result.monitor, spec):
    result.status.detail = "Overlay is outside the selected monitor"
    return
  var flags = WINDOW_BORDERLESS or WINDOW_HIGH_PIXEL_DENSITY or WINDOW_UTILITY
  if not spec.modal and not spec.windowed: flags = flags or WINDOW_ALWAYS_ON_TOP
  when defined(linux):
    if getCurrentVideoDriver() == nil or $getCurrentVideoDriver() != "wayland":
      result.status.detail = "External overlays require Wayland on Linux"
      return
    let display = waylandDisplay()
    let layer = newLayerShell()
    # Modal dialogs and undocked (windowed) panes on Sway are regular
    # windows (placed by IPC move) so they stay draggable/scratchpad-able;
    # layer surfaces cannot be moved by the user.
    let swayWindow = (spec.modal or spec.windowed) and swayCompositorAvailable()
    if not swayWindow and not spec.windowed and (spec.parentHandle.len == 0 or spec.preferLayer) and layer.layerShellAvailable(display):
      let props = createProperties()
      discard setStringProperty(props, PROP_WINDOW_CREATE_TITLE_STRING, spec.title.cstring)
      discard setNumberProperty(props, PROP_WINDOW_CREATE_WIDTH_NUMBER, spec.width)
      discard setNumberProperty(props, PROP_WINDOW_CREATE_HEIGHT_NUMBER, spec.height)
      discard setNumberProperty(props, PROP_WINDOW_CREATE_FLAGS_NUMBER, int64(flags))
      discard setBooleanProperty(props, PROP_WINDOW_CREATE_WAYLAND_SURFACE_ROLE_CUSTOM_BOOLEAN, true)
      result.window = createWindowWithProperties(props)
      destroyProperties(props)
      if result.window != nil:
        let surface = waylandSurface(result.window)
        let config = LayerConfig(output: result.monitor.id, level: layerOverlay,
          keyboard: if spec.passThrough: keyboardNone else: keyboardOnDemand,
          namespace: if spec.modal: "ellipse-dialog" else: "ellipse-popover")
        var position = LayerPlacement(x: spec.x, y: spec.y, width: spec.width, height: spec.height)
        if (not spec.passThrough or layer.ignorePointer(surface)) and
            layer.attachLayer(display, surface, config, addr position):
          result.layer = layer
          result.status = OverlayStatus(placement: overlayLayerAnchored)
          return
        destroyLayer(layer)
        destroyWindow(result.window)
        result.window = nil
      else:
        destroyLayer(layer)
    else:
      destroyLayer(layer)
    if spec.requireExact and not swayWindow:
      result.status.detail = "The Wayland compositor does not offer exact overlay placement"
      return
    result.window = createWindow(spec.title.cstring, spec.width, spec.height, flags or WINDOW_HIDDEN)
    if result.window != nil:
      result.swayWindow = swayWindow
      result.status = OverlayStatus(placement: overlayCompositorPlaced,
        detail: if swayWindow: "Sway places this dialog when it shows"
                else: "The Wayland compositor chooses the monitor and position")
  elif defined(windows):
    result.window = createWindow(spec.title.cstring, spec.width, spec.height, flags or WINDOW_HIDDEN)
    if result.window != nil:
      if spec.passThrough:
        let hwnd = getPointerProperty(getWindowProperties(result.window), PROP_WINDOW_WIN32_HWND_POINTER, nil)
        if hwnd == nil or setPassthrough(hwnd) == 0:
          result.close()
          result.status = OverlayStatus(placement: overlayFailed, detail: "Cannot set a click-through overlay")
          return
      discard result.updateNativeOverlay(spec)
  else:
    result.status.detail = "External overlays require Windows or Linux Wayland"
  if result.window == nil and result.status.detail.len == 0:
    result.status.detail = $getError()

proc showNativeOverlay*(native: var NativeOverlay; spec: OverlayWindowSpec): bool =
  if native.layer != nil: return true
  if not showWindow(native.window): return false
  when defined(windows):
    return native.updateNativeOverlay(spec)
  elif defined(linux):
    if spec.parentHandle.len > 0:
      native.parentBinding = importParent(waylandDisplay(), waylandSurface(native.window), spec.parentHandle)
      if native.parentBinding != nil:
        native.status.detail = "The Wayland compositor places this dialog relative to its parent"
    if native.swayWindow:
      return swayPositionWindow(native, spec, verify = false)
    if spec.passThrough:
      let outputs = newLayerShell()
      defer: outputs.destroyLayer()
      let display = waylandDisplay()
      let surface = waylandSurface(native.window)
      if not outputs.discoverOutputs(display) or not outputs.ignorePointer(surface):
        native.status = OverlayStatus(placement: overlayFailed, detail: "Cannot set a click-through overlay")
        return false
      surfaceCommit(surface)
      discard flushDisplay(display)
    return true
