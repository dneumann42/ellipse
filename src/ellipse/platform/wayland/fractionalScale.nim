## fractional-scale-v1 + viewporter for one wl_surface: the
## compositor preferred scale (120ths) and an optional destination
## size the buffer is scaled into. Roundtrips once at creation so
## the first preferred_scale lands; later changes arrive on the
## display normal dispatch (SDL queue), refreshing scale120.
## Destination state is double-buffered: commit the surface after
## setDestination for it to take effect.

import ../../wayland/protocol/[fractionalScale, viewporter]

type
  SurfaceScale* = ref object
    display: ptr WlDisplay
    registry: ptr WlProxy
    scaleObj: ptr WlProxy
    viewportObj: ptr WlProxy
    scale120*: uint32 = 120
    scaleListener: WpFractionalScaleV1Listener

proc onPreferredScale(data: pointer; proxy: ptr WlProxy;
                      scale: uint32) {.cdecl.} =
  let s = cast[SurfaceScale](data)
  if s != nil and scale > 0: s.scale120 = scale

proc preferredScale*(s: SurfaceScale): float32 {.inline.} =
  if s == nil: 1'f32 else: float32(s.scale120) / 120'f32

type Stage = object
  manager: ptr WlProxy
  viewporterG: ptr WlProxy

proc onGlobal(data: pointer; registry: ptr WlProxy; name: uint32;
              iface: cstring; version: uint32) {.cdecl.} =
  let g = cast[ptr Stage](data)
  if iface == nil or g == nil: return
  if $iface == "wp_fractional_scale_manager_v1" and g.manager == nil:
    g.manager = bindGlobal(registry, name,
                           addr wpFractionalScaleManagerV1Interface,
                           min(version, 1'u32))
  elif $iface == "wp_viewporter" and g.viewporterG == nil:
    g.viewporterG = bindGlobal(registry, name, addr wpViewporterInterface,
                               min(version, 1'u32))

proc onGlobalRemove(data: pointer; registry: ptr WlProxy;
                    name: uint32) {.cdecl.} =
  discard

proc newSurfaceScale*(display: ptr WlDisplay;
                      surface: ptr WlProxy): SurfaceScale =
  if display == nil or surface == nil: return nil
  ensureCoreTables()
  fractionalScale.ensureTables()
  viewporter.ensureTables()
  result = SurfaceScale(display: display)
  let s = result
  s.scaleListener = WpFractionalScaleV1Listener(
    preferredScale: onPreferredScale)
  var st: Stage
  var listener = WlRegistryListener(global: onGlobal,
                                    globalRemove: onGlobalRemove)
  s.registry = displayRegistry(display)
  if s.registry == nil: return nil
  if not addListener(s.registry, addr listener, addr st):
    destroyProxy(s.registry)
    return nil
  discard displayRoundtrip(display)
  discard displayRoundtrip(display)
  if st.manager == nil and st.viewporterG == nil:
    destroyProxy(s.registry)
    return nil
  if st.manager != nil:
    s.scaleObj = wpFractionalScaleManagerV1GetFractionalScale(
      st.manager, surface)
    if s.scaleObj != nil:
      discard addListener(s.scaleObj, addr s.scaleListener,
                          cast[pointer](s))
  if st.viewporterG != nil:
    s.viewportObj = wpViewporterGetViewport(st.viewporterG, surface)
  destroyProxy(s.registry)
  s.registry = nil
  discard displayRoundtrip(display)

proc setDestination*(s: SurfaceScale; width, height: int32) =
  ## Scale the buffer into this surface size on next commit.
  if s == nil or s.viewportObj == nil: return
  wpViewportSetDestination(s.viewportObj, width, height)

proc clearDestination*(s: SurfaceScale) =
  if s == nil or s.viewportObj == nil: return
  wpViewportSetDestination(s.viewportObj, -1, -1)

proc close*(s: SurfaceScale) =
  if s == nil: return
  if s.scaleObj != nil:
    wpFractionalScaleV1Destroy(s.scaleObj)
    destroyProxy(s.scaleObj)
    s.scaleObj = nil
  if s.viewportObj != nil:
    wpViewportDestroy(s.viewportObj)
    destroyProxy(s.viewportObj)
    s.viewportObj = nil
  if s.registry != nil:
    destroyProxy(s.registry)
    s.registry = nil
