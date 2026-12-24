import std/[dynlib, math, os]
import sdl3
import ../platform/layershell
import ./types

when defined(linux):
  import ../platform/wayland/[foreignParent, swayGeometry]

type DisplayListProc = proc(count: var cint): ptr UncheckedArray[DisplayID] {.cdecl, gcsafe, raises: [].}

let getDisplayList = block:
  # Resolve this import explicitly. Nim 2.4.4's incremental backend can
  # emit the same C symbol for SDL_GetDisplays and SDL_IOFromConstMem.
  # Keep the library reference alive for the lifetime of the function pointer.
  let library = loadLib(sdl3.LibName)
  if library == nil: nil
  else: cast[DisplayListProc](library.symAddr("SDL_GetDisplays"))

proc listDisplays(count: var cint): ptr UncheckedArray[DisplayID] =
  if getDisplayList == nil:
    discard setError("Could not resolve SDL_GetDisplays")
    return nil
  getDisplayList(count)

proc overlayDebug*(msg: string) =
  ## env-gated overlay diagnostics (ELLIPSE_OVERLAY_DEBUG=1)
  if getEnv("ELLIPSE_OVERLAY_DEBUG") != "1": return
  try:
    var f = open("/tmp/ellipse-overlay-debug.log", fmAppend)
    f.writeLine(msg)
    f.close()
  except CatchableError:
    discard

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
      raised*: bool  ## one-shot raise-to-top (sticky/focus) issued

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
    let displays = listDisplays(count)
    if displays == nil: return
    defer: sdlFree(displays)
    for i in 0 ..< count:
      let display = displays[i]
      let id = monitorId(display)
      var bounds: sdl3.Rect
      if id.len > 0 and getDisplayBounds(display, bounds):
        result.add OverlayMonitor(id: id, name: $getDisplayName(display),
          x: bounds.x, y: bounds.y, width: bounds.w, height: bounds.h,
          scale: getDisplayContentScale(display), units: OverlayMonitorUnits.PhysicalPixels)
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
    let displays = listDisplays(count)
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
        scale: scale, units: OverlayMonitorUnits.LogicalCoordinates)

func selectMonitor*(monitors: openArray[OverlayMonitor]; id: string): OverlayMonitor =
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

proc workArea*(monitor: OverlayMonitor): tuple[x, y, w, h: int32] =
  ## usable area (below bars/panels) in monitor units, monitor-relative.
  ## Sway: IPC workspace rect. Elsewhere: SDL display usable bounds
  ## (work area on Windows/X11; Wayland compositors without strut
  ## reporting give the full output, where a plain sized-to-fill
  ## window still leaves the shell panel drawn above it).
  result = (0'i32, 0'i32, monitor.width, monitor.height)
  if monitor.id.len == 0: return
  when defined(linux):
    if swayCompositorAvailable():
      overlayDebug("workArea sway query mon=" & monitor.id)
      let wa = swayWorkArea(monitor.id)
      overlayDebug("workArea sway result mon=" & wa.monitor & " " &
        $wa.x & "," & $wa.y & " " & $wa.width & "x" & $wa.height)
      if wa.monitor.len > 0 and wa.width > 0 and wa.height > 0:
        return (wa.x - monitor.x, wa.y - monitor.y, wa.width, wa.height)
  var count: cint
  let displays = listDisplays(count)
  if displays == nil: return
  defer: sdlFree(displays)
  for i in 0 ..< count:
    var b: sdl3.Rect
    if getDisplayBounds(displays[i], b) and
        (b.x, b.y, b.w, b.h) ==
        (monitor.x, monitor.y, monitor.width, monitor.height):
      var u: sdl3.Rect
      if getDisplayUsableBounds(displays[i], u) and u.w > 0 and u.h > 0:
        result = (u.x - monitor.x, u.y - monitor.y, u.w, u.h)
      break

proc nativeSize*(monitor: OverlayMonitor; w, h: float32): tuple[w, h: int32] =
  let scale = if monitor.units == OverlayMonitorUnits.PhysicalPixels: max(1, monitor.scale) else: 1'f32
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

  proc swayPositionWindow*(native: var NativeOverlay; spec: OverlayWindowSpec;
                           verify = true; restoreFromFullscreen = false): bool =
    ## Place (and keep placing) this dialog as a regular Sway window:
    ## move by pid, then correct once by the measured content offset
    ## (the move command positions the frame, the spec asks for the
    ## content origin). A regular view stays user-draggable in Sway,
    ## unlike a layer-shell surface.
    let gx = native.monitor.x + spec.x
    let gy = native.monitor.y + spec.y
    let pid = getCurrentProcessId()
    if verify and (spec.resizable or spec.fullscreen or restoreFromFullscreen):
      ## Sway may ignore SDL size requests for existing floating windows;
      ## the IPC resize set is authoritative for user-resized panes
      let resized = swayResizeWindow(pid, spec.width, spec.height)
      overlayDebug("swayResize " & $spec.width & "x" & $spec.height &
        " -> " & $resized)
    let moved = swayMoveWindow(pid, gx, gy)
    overlayDebug("swayMove " & $gx & "," & $gy & " -> " & $moved &
      " verify=" & $verify)
    if not moved:
      native.status = OverlayStatus(placement: OverlayPlacement.CompositorPlaced,
        detail: "Sway did not move this dialog to the requested position")
      return true
    if not verify:
      # Pre-commit geometry is provisional (CSD settles on first buffer);
      # the caller re-runs this with verify after presenting frame one.
      native.status = OverlayStatus(placement: OverlayPlacement.CompositorPlaced,
        detail: "Sway places this dialog when it shows")
      return true
    var geo = settledSwayGeo(native.window)
    for _ in 0 ..< 3:
      if geo.monitor.len == 0 or (geo.x == gx and geo.y == gy): break
      discard swayMoveWindow(pid, gx + (gx - geo.x), gy + (gy - geo.y))
      geo = settledSwayGeo(native.window)
    overlayDebug("swayGeo x=" & $geo.x & " y=" & $geo.y & " w=" & $geo.width &
      " h=" & $geo.height & " mon=" & geo.monitor)
    if geo.monitor == native.monitor.id and geo.x == gx and geo.y == gy:
      native.status = OverlayStatus(placement: OverlayPlacement.Positioned)
    elif spec.requireExact:
      native.status = OverlayStatus(placement: OverlayPlacement.Failed,
        detail: "Sway did not place this dialog at the requested position")
      return false
    else:
      native.status = OverlayStatus(placement: OverlayPlacement.CompositorPlaced,
        detail: "Sway placed this dialog near the requested position")
    if spec.onTop and not native.raised:
      let raisedOk = swayRaiseWindow(pid)
      overlayDebug("swayRaise -> " & $raisedOk)
      if raisedOk:
        ## one-shot raise to the top of the stack (window is floating and
        ## placed by now); retry on a later configure if Sway refused
        native.raised = true
    true

func overlayHitTest*(spec: OverlayWindowSpec; x, y, w, h: cint): HitTestResult =
  if spec.passThrough or spec.fullscreen or x < 0 or y < 0 or x >= w or y >= h:
    return HITTEST_NORMAL
  const ResizeBorder = 5
  if spec.resizable:
    if y < ResizeBorder:
      if x < ResizeBorder: return HITTEST_RESIZE_TOPLEFT
      if x >= w - ResizeBorder: return HITTEST_RESIZE_TOPRIGHT
      return HITTEST_RESIZE_TOP
    if y >= h - ResizeBorder:
      if x < ResizeBorder: return HITTEST_RESIZE_BOTTOMLEFT
      if x >= w - ResizeBorder: return HITTEST_RESIZE_BOTTOMRIGHT
      return HITTEST_RESIZE_BOTTOM
    if x < ResizeBorder: return HITTEST_RESIZE_LEFT
    if x >= w - ResizeBorder: return HITTEST_RESIZE_RIGHT
  if x >= spec.drag.left and x < w - spec.drag.right and
      y >= spec.drag.top and y - spec.drag.top < spec.drag.height:
    return HITTEST_DRAGGABLE
  HITTEST_NORMAL

proc nativeOverlayHitTest*(window: Window; point: ptr Point;
                           data: pointer): HitTestResult {.cdecl.} =
  var w, h: cint
  if (getWindowFlags(window) and WINDOW_FULLSCREEN) != 0 or
      not getWindowSize(window, w, h):
    return HITTEST_NORMAL
  cast[ptr OverlayWindowSpec](data)[].overlayHitTest(point.x, point.y, w, h)

proc updateNativeOverlay*(native: var NativeOverlay; spec: OverlayWindowSpec;
                          restoreFromFullscreen = false): bool =
  if not overlayFits(native.monitor, spec):
    native.status = OverlayStatus(placement: OverlayPlacement.Failed, detail: "Overlay is outside the selected monitor")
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
        native.status = OverlayStatus(placement: OverlayPlacement.Failed,
          detail: "The Wayland compositor does not offer exact overlay placement")
        return false
    discard setWindowSize(native.window, spec.width, spec.height)
    when defined(linux):
      if native.swayWindow:
        return swayPositionWindow(native, spec, restoreFromFullscreen = restoreFromFullscreen)
    when defined(windows):
      let positioned = positionWindows(native.window, native.monitor, spec)
      native.status = if positioned: OverlayStatus(placement: OverlayPlacement.Positioned)
        else: OverlayStatus(placement: if spec.requireExact: OverlayPlacement.Failed else: OverlayPlacement.CompositorPlaced,
                            detail: "Windows did not apply the requested coordinates")
  native.status.placement != OverlayPlacement.Failed

proc createNativeOverlay*(specIn: OverlayWindowSpec;
                          monitors: openArray[OverlayMonitor] = overlayMonitors()): NativeOverlay =
  var spec = specIn
  result.status.placement = OverlayPlacement.Failed
  result.monitor = selectMonitor(monitors, spec.monitor)
  if result.monitor.id.len == 0:
    result.status.detail = "Overlay monitor is unavailable"
    return
  if spec.windowed:
    ## anchored popout: clamp an oversized request onto the monitor
    ## rather than failing the window (parent clamps too; belt and braces)
    spec.width = min(spec.width, result.monitor.width)
    spec.height = min(spec.height, result.monitor.height)
    spec.x = clamp(spec.x, 0'i32, max(0'i32, result.monitor.width - spec.width))
    spec.y = clamp(spec.y, 0'i32, max(0'i32, result.monitor.height - spec.height))
  if not overlayFits(result.monitor, spec):
    result.status.detail = "Overlay is outside the selected monitor"
    return
  var flags = WINDOW_BORDERLESS or WINDOW_HIGH_PIXEL_DENSITY or WINDOW_UTILITY
  if spec.resizable: flags = flags or WINDOW_RESIZABLE
  if spec.onTop: flags = flags or WINDOW_ALWAYS_ON_TOP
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
        let config = LayerConfig(output: result.monitor.id, level: LayerLevel.Overlay,
          keyboard: if spec.passThrough: KeyboardMode.None else: KeyboardMode.OnDemand,
          namespace: if spec.modal: "ellipse-dialog" else: "ellipse-popover")
        var position = LayerPlacement(x: spec.x, y: spec.y, width: spec.width, height: spec.height)
        if (not spec.passThrough or layer.ignorePointer(surface)) and
            layer.attachLayer(display, surface, config, addr position):
          result.layer = layer
          result.status = OverlayStatus(placement: OverlayPlacement.LayerAnchored)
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
      result.status = OverlayStatus(placement: OverlayPlacement.CompositorPlaced,
        detail: if swayWindow: "Sway places this dialog when it shows"
                else: "The Wayland compositor chooses the monitor and position")
  elif defined(windows):
    result.window = createWindow(spec.title.cstring, spec.width, spec.height, flags or WINDOW_HIDDEN)
    if result.window != nil:
      if spec.passThrough:
        let hwnd = getPointerProperty(getWindowProperties(result.window), PROP_WINDOW_WIN32_HWND_POINTER, nil)
        if hwnd == nil or setPassthrough(hwnd) == 0:
          result.close()
          result.status = OverlayStatus(placement: OverlayPlacement.Failed, detail: "Cannot set a click-through overlay")
          return
      discard result.updateNativeOverlay(spec)
  else:
    result.status.detail = "External overlays require Windows or Linux Wayland"
  if result.window != nil and spec.resizable:
    ## floor for user drag-resizes: matches the dock zone minimum, so a
    ## pane popped out at its UI size is never enlarged by the hint
    discard setWindowMinimumSize(result.window, 110, 90)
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
        native.status = OverlayStatus(placement: OverlayPlacement.Failed, detail: "Cannot set a click-through overlay")
        return false
      surfaceCommit(surface)
      discard flushDisplay(display)
    return true
