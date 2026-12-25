## Windows stub for native Wayland overlay windows: external overlays are
## unsupported, creation always fails so callers fall back to in-app.

import std/[math, os]
import sdl3
import ../platform/layershellStub
import ./types

export layershellStub

type
  NativeOverlay* = object
    window*: Window
    layer*: LayerShell
    monitor*: OverlayMonitor
    status*: OverlayStatus

proc overlayDebug*(msg: string) =
  if getEnv("ELLIPSE_OVERLAY_DEBUG").len > 0:
    stderr.writeLine("[overlay] " & msg)

proc listDisplays(count: var cint): ptr UncheckedArray[DisplayID] =
  getDisplays(count)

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

{.emit: """
#include <windows.h>
static int ellipseOverlayMonitorInfo(void *monitor, MONITORINFOEXW *info) {
  return GetMonitorInfoW((HMONITOR)monitor, (MONITORINFO *)info);
}
""".}

proc overlayMonitors*(): seq[OverlayMonitor] =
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

func selectMonitor*(monitors: openArray[OverlayMonitor]; id: string): OverlayMonitor =
  for monitor in monitors:
    if id.len == 0 or monitor.id == id: return monitor

proc parentMonitor*(monitors: openArray[OverlayMonitor]; window: Window): OverlayMonitor =
  if window == nil: return
  let display = getDisplayForWindow(window)
  let id = monitorId(display)
  if id.len > 0: return selectMonitor(monitors, id)

proc nativeParentHandle*(window: Window): string = ""

proc overlayFits*(monitor: OverlayMonitor; spec: OverlayWindowSpec): bool =
  spec.x >= 0 and spec.y >= 0 and spec.width > 0 and spec.height > 0 and
    int64(spec.x) + spec.width <= monitor.width and
    int64(spec.y) + spec.height <= monitor.height

proc workArea*(monitor: OverlayMonitor): tuple[x, y, w, h: int32] =
  result = (0'i32, 0'i32, monitor.width, monitor.height)
  if monitor.id.len == 0: return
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

proc close*(native: var NativeOverlay) = discard

proc swayPositionWindow*(native: var NativeOverlay; spec: OverlayWindowSpec;
                         verify = true; restoreFromFullscreen = false): bool = false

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
  native.status = OverlayStatus(placement: OverlayPlacement.Failed,
    detail: "External overlays are unsupported on Windows")
  false

proc createNativeOverlay*(specIn: OverlayWindowSpec;
                          monitors: openArray[OverlayMonitor] = overlayMonitors()): NativeOverlay =
  result.status.placement = OverlayPlacement.Failed
  result.monitor = selectMonitor(monitors, specIn.monitor)
  result.status.detail = "External overlays are unsupported on Windows"

proc showNativeOverlay*(native: var NativeOverlay; spec: OverlayWindowSpec): bool = false
