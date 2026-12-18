## Pure-Nim libwayland-client FFI. Listeners: cdecl proc fields + data
## ptr (conventionally the wrapper owning the listener struct).

when defined(linux):
  {.passL: "-lwayland-client".}
  {.passC: "-Wno-error=incompatible-pointer-types -Wno-incompatible-pointer-types".}

when defined(linux):
  type
    WlDisplay* {.importc: "struct wl_display", header: "<wayland-client.h>".} = object
    WlProxy* {.importc: "struct wl_proxy", header: "<wayland-client.h>".} = object
    WlEventQueue* {.importc: "struct wl_event_queue", header: "<wayland-client.h>".} = object

    WlMessage* {.importc: "struct wl_message", header: "<wayland-client.h>".} = object
      name* {.importc: "name".}: cstring
      signature* {.importc: "signature".}: cstring
      types* {.importc: "types".}: ptr ptr WlInterface

    WlInterface* {.importc: "struct wl_interface", header: "<wayland-client.h>".} = object
      name* {.importc: "name".}: cstring
      version* {.importc: "version".}: cint
      methodCount* {.importc: "method_count".}: cint
      methods* {.importc: "methods".}: ptr WlMessage
      eventCount* {.importc: "event_count".}: cint
      events* {.importc: "events".}: ptr WlMessage

    WlArray* {.importc: "struct wl_array", header: "<wayland-client.h>".} = object
      size* {.importc: "size".}: csize_t
      alloc* {.importc: "alloc".}: csize_t
      data* {.importc: "data".}: pointer

    WlArgument* {.importc: "union wl_argument", header: "<wayland-client.h>", union.} = object
      i* {.importc: "i".}: cint
      u* {.importc: "u".}: uint32
      f* {.importc: "f".}: cint
      s* {.importc: "s".}: cstring
      o* {.importc: "o".}: ptr WlProxy
      n* {.importc: "n".}: uint32
      a* {.importc: "a".}: ptr WlArray
      h* {.importc: "h".}: cint
else:
  # Off-Linux stubs keep protocol modules compiling; FFI calls no-op.
  type
    WlDisplay* = object
    WlProxy* = object
    WlEventQueue* = object

    WlMessage* = object
      name*: cstring
      signature*: cstring
      types*: ptr ptr WlInterface

    WlInterface* = object
      name*: cstring
      version*: cint
      methodCount*: cint
      methods*: ptr WlMessage
      eventCount*: cint
      events*: ptr WlMessage

    WlArray* = object
      size*: csize_t
      alloc*: csize_t
      data*: pointer

    WlArgument* {.union.} = object
      i*: cint
      u*: uint32
      f*: cint
      s*: cstring
      o*: ptr WlProxy
      n*: uint32
      a*: ptr WlArray
      h*: cint

when defined(linux):
  proc wlDisplayConnect(name: cstring): ptr WlDisplay {.
    importc: "wl_display_connect", header: "<wayland-client.h>".}
  proc wlDisplayDisconnect(display: ptr WlDisplay) {.
    importc: "wl_display_disconnect", header: "<wayland-client.h>".}
  proc wlDisplayGetFd(display: ptr WlDisplay): cint {.
    importc: "wl_display_get_fd", header: "<wayland-client.h>".}
  proc wlDisplayGetRegistry(display: ptr WlDisplay): ptr WlProxy {.
    importc: "wl_display_get_registry", header: "<wayland-client.h>".}
  proc wlDisplayRoundtrip(display: ptr WlDisplay): cint {.
    importc: "wl_display_roundtrip", header: "<wayland-client.h>".}
  proc wlDisplayDispatchPending(display: ptr WlDisplay): cint {.
    importc: "wl_display_dispatch_pending", header: "<wayland-client.h>".}
  proc wlDisplayDispatch(display: ptr WlDisplay): cint {.
    importc: "wl_display_dispatch", header: "<wayland-client.h>".}
  proc wlDisplayPrepareRead(display: ptr WlDisplay): cint {.
    importc: "wl_display_prepare_read", header: "<wayland-client.h>".}
  proc wlDisplayReadEvents(display: ptr WlDisplay): cint {.
    importc: "wl_display_read_events", header: "<wayland-client.h>".}
  proc wlDisplayCancelRead(display: ptr WlDisplay) {.
    importc: "wl_display_cancel_read", header: "<wayland-client.h>".}
  proc wlDisplayFlush(display: ptr WlDisplay): cint {.
    importc: "wl_display_flush", header: "<wayland-client.h>".}
  proc wlDisplayGetError(display: ptr WlDisplay): cint {.
    importc: "wl_display_get_error", header: "<wayland-client.h>".}
  proc wlProxyMarshalArray(proxy: ptr WlProxy; opcode: uint32; args: ptr WlArgument) {.
    importc: "wl_proxy_marshal_array", header: "<wayland-client.h>".}
  proc wlProxyMarshalArrayConstructor(proxy: ptr WlProxy; opcode: uint32;
      args: ptr WlArgument; iface: ptr WlInterface): ptr WlProxy {.
    importc: "wl_proxy_marshal_array_constructor", header: "<wayland-client.h>".}
  proc wlProxyMarshalArrayConstructorVersioned(proxy: ptr WlProxy; opcode: uint32;
      args: ptr WlArgument; iface: ptr WlInterface; version: uint32): ptr WlProxy {.
    importc: "wl_proxy_marshal_array_constructor_versioned", header: "<wayland-client.h>".}
  proc wlProxyDestroy(proxy: ptr WlProxy) {.
    importc: "wl_proxy_destroy", header: "<wayland-client.h>".}
  proc wlProxyAddListener(proxy: ptr WlProxy; impl: pointer; data: pointer): cint {.
    importc: "wl_proxy_add_listener", header: "<wayland-client.h>".}
  proc wlProxySetUserData(proxy: ptr WlProxy; data: pointer) {.
    importc: "wl_proxy_set_user_data", header: "<wayland-client.h>".}
  proc wlProxyGetUserData(proxy: ptr WlProxy): pointer {.
    importc: "wl_proxy_get_user_data", header: "<wayland-client.h>".}
  proc wlProxyGetVersion(proxy: ptr WlProxy): uint32 {.
    importc: "wl_proxy_get_version", header: "<wayland-client.h>".}

proc argInt*(v: cint): WlArgument {.inline.} = WlArgument(i: v)
proc argUint*(v: uint32): WlArgument {.inline.} = WlArgument(u: v)
proc argFixed*(v: cint): WlArgument {.inline.} = WlArgument(f: v)
proc argString*(v: cstring): WlArgument {.inline.} = WlArgument(s: v)
proc argObject*(v: ptr WlProxy): WlArgument {.inline.} = WlArgument(o: v)
proc argNewId*(): WlArgument {.inline.} = WlArgument(n: 0'u32)
proc argArray*(v: ptr WlArray): WlArgument {.inline.} = WlArgument(a: v)
proc argFd*(v: cint): WlArgument {.inline.} = WlArgument(h: v)

proc argsPtr(args: openArray[WlArgument]): ptr WlArgument {.inline.} =
  if args.len > 0: cast[ptr WlArgument](unsafeAddr args[0]) else: nil

proc marshal*(proxy: ptr WlProxy; opcode: uint32; args: openArray[WlArgument]) =
  if proxy == nil: return
  when defined(linux):
    wlProxyMarshalArray(proxy, opcode, argsPtr(args))

proc marshalConstructor*(proxy: ptr WlProxy; opcode: uint32;
    iface: ptr WlInterface; args: openArray[WlArgument]): ptr WlProxy =
  if proxy == nil: return nil
  when defined(linux):
    result = wlProxyMarshalArrayConstructor(proxy, opcode, argsPtr(args), iface)
  else:
    discard iface

proc marshalConstructorVersioned*(proxy: ptr WlProxy; opcode: uint32;
    iface: ptr WlInterface; version: uint32;
    args: openArray[WlArgument]): ptr WlProxy =
  if proxy == nil: return nil
  when defined(linux):
    result = wlProxyMarshalArrayConstructorVersioned(proxy, opcode, argsPtr(args), iface, version)

proc bindGlobal*(registry: ptr WlProxy; name: uint32;
    iface: ptr WlInterface; version: uint32): ptr WlProxy =
  marshalConstructorVersioned(registry, 0, iface, version,
    [argUint(name), argString(iface.name), argUint(version), argNewId()])

proc destroyProxy*(proxy: ptr WlProxy) =
  if proxy == nil: return
  when defined(linux): wlProxyDestroy(proxy)

proc addListener*(proxy: ptr WlProxy; impl: pointer; data: pointer): bool =
  if proxy == nil: return false
  when defined(linux): result = wlProxyAddListener(proxy, impl, data) == 0

proc setUserData*(proxy: ptr WlProxy; data: pointer) =
  if proxy != nil:
    when defined(linux): wlProxySetUserData(proxy, data)

proc getUserData*(proxy: ptr WlProxy): pointer =
  if proxy != nil:
    when defined(linux): result = wlProxyGetUserData(proxy)

proc proxyVersion*(proxy: ptr WlProxy): uint32 =
  if proxy != nil:
    when defined(linux): result = wlProxyGetVersion(proxy)

proc displayConnect*(name: string = ""): ptr WlDisplay =
  when defined(linux):
    result = wlDisplayConnect(if name.len > 0: name.cstring else: nil)

proc displayDisconnect*(display: ptr WlDisplay) =
  if display != nil:
    when defined(linux): wlDisplayDisconnect(display)

proc displayFd*(display: ptr WlDisplay): cint =
  if display != nil:
    when defined(linux): result = wlDisplayGetFd(display)

proc displayRegistry*(display: ptr WlDisplay): ptr WlProxy =
  if display != nil:
    when defined(linux): result = wlDisplayGetRegistry(display)

proc displayRoundtrip*(display: ptr WlDisplay): bool =
  if display != nil:
    when defined(linux): result = wlDisplayRoundtrip(display) >= 0

proc dispatchPending*(display: ptr WlDisplay): int =
  if display != nil:
    when defined(linux): result = int(wlDisplayDispatchPending(display))

proc flushDisplay*(display: ptr WlDisplay): bool =
  if display != nil:
    when defined(linux): result = wlDisplayFlush(display) >= 0

proc displayError*(display: ptr WlDisplay): bool =
  if display != nil:
    when defined(linux): result = wlDisplayGetError(display) != 0

proc prepareRead*(display: ptr WlDisplay): bool =
  if display != nil:
    when defined(linux): result = wlDisplayPrepareRead(display) == 0

proc readEvents*(display: ptr WlDisplay): bool =
  if display != nil:
    when defined(linux): result = wlDisplayReadEvents(display) >= 0

proc cancelRead*(display: ptr WlDisplay) =
  if display != nil:
    when defined(linux): wlDisplayCancelRead(display)

proc dispatch*(display: ptr WlDisplay): int =
  if display != nil:
    when defined(linux): result = int(wlDisplayDispatch(display))

var
  wlDummyTypes: array[1, ptr WlInterface]
  wlOutputTypesGeometry: array[8, ptr WlInterface]
  wlOutputTypesMode: array[4, ptr WlInterface]
  wlOutputTypesName: array[1, ptr WlInterface]
  wlOutputRequests: array[1, WlMessage]
  wlOutputEvents: array[6, WlMessage]
  wlOutputInterface*: WlInterface
  wlSeatTypesPointer: array[1, ptr WlInterface]
  wlSeatTypesKeyboard: array[1, ptr WlInterface]
  wlSeatTypesTouch: array[1, ptr WlInterface]
  wlSeatRequests: array[4, WlMessage]
  wlSeatEvents: array[2, WlMessage]
  wlSeatInterface*: WlInterface
  wlKeyboardTypesEnter: array[3, ptr WlInterface]
  wlKeyboardRequests: array[1, WlMessage]
  wlKeyboardEvents: array[6, WlMessage]
  wlKeyboardInterface*: WlInterface
  wlPointerTypesEnter: array[4, ptr WlInterface]
  wlPointerTypesLeave: array[2, ptr WlInterface]
  wlPointerTypesMotion: array[3, ptr WlInterface]
  wlPointerTypesButton: array[4, ptr WlInterface]
  wlPointerTypesAxis: array[3, ptr WlInterface]
  wlPointerRequests: array[2, WlMessage]
  wlPointerEvents: array[6, WlMessage]
  wlPointerInterface*: WlInterface
  wlSurfaceRequests: array[11, WlMessage]
  wlSurfaceEvents: array[2, WlMessage]
  wlSurfaceInterface*: WlInterface
  wlTouchInterface*: WlInterface
  wlCallbackInterface*: WlInterface
  wlRegistryRequests: array[2, WlMessage]
  wlRegistryEvents: array[2, WlMessage]
  wlRegistryInterface*: WlInterface
  coreTablesReady = false

proc initCoreTables() =
  if coreTablesReady: return
  coreTablesReady = true
  wlTouchInterface = WlInterface(name: "wl_touch", version: 6)
  wlCallbackInterface = WlInterface(name: "wl_callback", version: 1)
  wlSeatTypesPointer[0] = addr wlPointerInterface
  wlSeatTypesKeyboard[0] = addr wlKeyboardInterface
  wlSeatTypesTouch[0] = addr wlTouchInterface
  wlSeatRequests = [
    WlMessage(name: "get_pointer", signature: "n", types: addr wlSeatTypesPointer[0]),
    WlMessage(name: "get_keyboard", signature: "n", types: addr wlSeatTypesKeyboard[0]),
    WlMessage(name: "get_touch", signature: "n", types: addr wlSeatTypesTouch[0]),
    WlMessage(name: "release", signature: "5", types: addr wlDummyTypes[0]),
  ]
  wlSeatEvents = [
    WlMessage(name: "capabilities", signature: "u", types: addr wlDummyTypes[0]),
    WlMessage(name: "name", signature: "2s", types: addr wlDummyTypes[0]),
  ]
  wlSeatInterface = WlInterface(name: "wl_seat", version: 5,
    methodCount: 4, methods: addr wlSeatRequests[0],
    eventCount: 2, events: addr wlSeatEvents[0])
  wlKeyboardTypesEnter[1] = addr wlSurfaceInterface
  wlKeyboardRequests = [
    WlMessage(name: "release", signature: "3", types: addr wlDummyTypes[0]),
  ]
  wlKeyboardEvents = [
    WlMessage(name: "keymap", signature: "uh", types: addr wlDummyTypes[0]),
    WlMessage(name: "enter", signature: "uoua", types: addr wlKeyboardTypesEnter[0]),
    WlMessage(name: "leave", signature: "uo", types: addr wlKeyboardTypesEnter[0]),
    WlMessage(name: "key", signature: "uuuu", types: addr wlDummyTypes[0]),
    WlMessage(name: "modifiers", signature: "uuuuu", types: addr wlDummyTypes[0]),
    WlMessage(name: "repeat_info", signature: "4ii", types: addr wlDummyTypes[0]),
  ]
  wlKeyboardInterface = WlInterface(name: "wl_keyboard", version: 4,
    methodCount: 1, methods: addr wlKeyboardRequests[0],
    eventCount: 6, events: addr wlKeyboardEvents[0])
  wlPointerTypesEnter[1] = addr wlSurfaceInterface
  wlPointerTypesLeave[1] = addr wlSurfaceInterface
  wlPointerRequests = [
    WlMessage(name: "set_cursor", signature: "uoii", types: addr wlPointerTypesEnter[0]),
    WlMessage(name: "release", signature: "3", types: addr wlDummyTypes[0]),
  ]
  wlPointerEvents = [
    WlMessage(name: "enter", signature: "uoff", types: addr wlPointerTypesEnter[0]),
    WlMessage(name: "leave", signature: "uo", types: addr wlPointerTypesLeave[0]),
    WlMessage(name: "motion", signature: "uff", types: addr wlPointerTypesMotion[0]),
    WlMessage(name: "button", signature: "uuuu", types: addr wlPointerTypesButton[0]),
    WlMessage(name: "axis", signature: "uff", types: addr wlPointerTypesAxis[0]),
    WlMessage(name: "frame", signature: "", types: addr wlDummyTypes[0]),
  ]
  wlPointerInterface = WlInterface(name: "wl_pointer", version: 4,
    methodCount: 2, methods: addr wlPointerRequests[0],
    eventCount: 6, events: addr wlPointerEvents[0])
  wlOutputRequests = [
    WlMessage(name: "release", signature: "3", types: addr wlDummyTypes[0]),
  ]
  wlOutputEvents = [
    WlMessage(name: "geometry", signature: "iiiiissi", types: addr wlOutputTypesGeometry[0]),
    WlMessage(name: "mode", signature: "uiii", types: addr wlOutputTypesMode[0]),
    WlMessage(name: "done", signature: "", types: addr wlDummyTypes[0]),
    WlMessage(name: "scale", signature: "i", types: addr wlDummyTypes[0]),
    WlMessage(name: "name", signature: "4s", types: addr wlOutputTypesName[0]),
    WlMessage(name: "description", signature: "4s", types: addr wlOutputTypesName[0]),
  ]
  wlOutputInterface = WlInterface(name: "wl_output", version: 4,
    methodCount: 1, methods: addr wlOutputRequests[0],
    eventCount: 6, events: addr wlOutputEvents[0])
  wlSurfaceRequests[0] = WlMessage(name: "destroy", signature: "", types: addr wlDummyTypes[0])
  wlSurfaceRequests[1] = WlMessage(name: "attach", signature: "oii", types: addr wlDummyTypes[0])
  wlSurfaceRequests[2] = WlMessage(name: "damage", signature: "iiii", types: addr wlDummyTypes[0])
  wlSurfaceRequests[3] = WlMessage(name: "frame", signature: "n", types: addr wlDummyTypes[0])
  wlSurfaceRequests[4] = WlMessage(name: "set_opaque_region", signature: "o", types: addr wlDummyTypes[0])
  wlSurfaceRequests[5] = WlMessage(name: "set_input_region", signature: "o", types: addr wlDummyTypes[0])
  wlSurfaceRequests[6] = WlMessage(name: "commit", signature: "", types: addr wlDummyTypes[0])
  wlSurfaceRequests[7] = WlMessage(name: "set_buffer_transform", signature: "2i", types: addr wlDummyTypes[0])
  wlSurfaceRequests[8] = WlMessage(name: "set_buffer_scale", signature: "3i", types: addr wlDummyTypes[0])
  wlSurfaceRequests[9] = WlMessage(name: "damage_buffer", signature: "4iiii", types: addr wlDummyTypes[0])
  wlSurfaceRequests[10] = WlMessage(name: "offset", signature: "5ii", types: addr wlDummyTypes[0])
  wlSurfaceEvents[0] = WlMessage(name: "enter", signature: "o", types: addr wlDummyTypes[0])
  wlSurfaceEvents[1] = WlMessage(name: "leave", signature: "o", types: addr wlDummyTypes[0])
  wlSurfaceInterface = WlInterface(name: "wl_surface", version: 6,
    methodCount: 11, methods: addr wlSurfaceRequests[0],
    eventCount: 2, events: addr wlSurfaceEvents[0])
  wlRegistryRequests = [
    WlMessage(name: "bind", signature: "un", types: addr wlDummyTypes[0]),
    WlMessage(name: "release", signature: "5", types: addr wlDummyTypes[0]),
  ]
  wlRegistryEvents = [
    WlMessage(name: "global", signature: "uss", types: addr wlDummyTypes[0]),
    WlMessage(name: "global_remove", signature: "u", types: addr wlDummyTypes[0]),
  ]
  wlRegistryInterface = WlInterface(name: "wl_registry", version: 1,
    methodCount: 2, methods: addr wlRegistryRequests[0],
    eventCount: 2, events: addr wlRegistryEvents[0])

proc ensureCoreTables*() =
  initCoreTables()

type
  WlRegistryListener* = object
    global*: proc(data: pointer; registry: ptr WlProxy; name: uint32;
                  iface: cstring; version: uint32) {.cdecl.}
    globalRemove*: proc(data: pointer; registry: ptr WlProxy; name: uint32) {.cdecl.}

  WlOutputListener* = object
    geometry*: proc(data: pointer; output: ptr WlProxy; x, y, physW, physH,
                    subpixel: cint; make, model: cstring; transform: cint) {.cdecl.}
    mode*: proc(data: pointer; output: ptr WlProxy; flags: uint32; w, h,
                refresh: cint) {.cdecl.}
    done*: proc(data: pointer; output: ptr WlProxy) {.cdecl.}
    scale*: proc(data: pointer; output: ptr WlProxy; factor: cint) {.cdecl.}
    name*: proc(data: pointer; output: ptr WlProxy; name: cstring) {.cdecl.}
    description*: proc(data: pointer; output: ptr WlProxy;
                       description: cstring) {.cdecl.}

  WlSeatListener* = object
    capabilities*: proc(data: pointer; seat: ptr WlProxy; caps: uint32) {.cdecl.}
    name*: proc(data: pointer; seat: ptr WlProxy; name: cstring) {.cdecl.}

  WlKeyboardListener* = object
    keymap*: proc(data: pointer; keyboard: ptr WlProxy; format: uint32;
                  fd: cint) {.cdecl.}
    enter*: proc(data: pointer; keyboard: ptr WlProxy; serial: uint32;
                 surface: ptr WlProxy; keys: ptr WlArray) {.cdecl.}
    leave*: proc(data: pointer; keyboard: ptr WlProxy; serial: uint32;
                 surface: ptr WlProxy) {.cdecl.}
    key*: proc(data: pointer; keyboard: ptr WlProxy; serial, time, key,
               state: uint32) {.cdecl.}
    modifiers*: proc(data: pointer; keyboard: ptr WlProxy; serial: uint32;
                     depressed, latched, locked, group: uint32) {.cdecl.}
    repeatInfo*: proc(data: pointer; keyboard: ptr WlProxy; rate,
                      delay: cint) {.cdecl.}

proc surfaceCommit*(surface: ptr WlProxy) =
  marshal(surface, 6, [])
