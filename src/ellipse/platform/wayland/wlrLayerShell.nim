## Hand-written wlr-layer-shell tables (match wayland-scanner output).
## xdg_popup is a stub types entry only; no popup support yet.

import ../../wayland/client

var
  dummyTypes: array[1, ptr WlInterface]
  shellGetLayerSurfaceTypes: array[5, ptr WlInterface]
  surfaceGetPopupTypes: array[1, ptr WlInterface]
  shellRequests: array[2, WlMessage]
  surfaceRequests: array[10, WlMessage]
  surfaceEvents: array[2, WlMessage]
  zwlrLayerShellInterface*: WlInterface
  zwlrLayerSurfaceInterface*: WlInterface
  xdgPopupInterface*: WlInterface
  layerShellTablesReady = false

proc initLayerShellTables() =
  if layerShellTablesReady: return
  layerShellTablesReady = true
  ensureCoreTables()
  xdgPopupInterface = WlInterface(name: "xdg_popup", version: 2)
  shellGetLayerSurfaceTypes[1] = addr wlSurfaceInterface
  shellGetLayerSurfaceTypes[2] = addr wlOutputInterface
  surfaceGetPopupTypes[0] = addr xdgPopupInterface
  shellRequests[0] = WlMessage(name: "get_layer_surface", signature: "no?ous",
    types: addr shellGetLayerSurfaceTypes[0])
  shellRequests[1] = WlMessage(name: "destroy", signature: "3",
    types: addr dummyTypes[0])
  zwlrLayerShellInterface = WlInterface(name: "zwlr_layer_shell_v1", version: 5,
    methodCount: 2, methods: addr shellRequests[0])
  surfaceRequests[0] = WlMessage(name: "set_size", signature: "uu", types: addr dummyTypes[0])
  surfaceRequests[1] = WlMessage(name: "set_anchor", signature: "u", types: addr dummyTypes[0])
  surfaceRequests[2] = WlMessage(name: "set_exclusive_zone", signature: "i", types: addr dummyTypes[0])
  surfaceRequests[3] = WlMessage(name: "set_margin", signature: "iiii", types: addr dummyTypes[0])
  surfaceRequests[4] = WlMessage(name: "set_keyboard_interactivity", signature: "u", types: addr dummyTypes[0])
  surfaceRequests[5] = WlMessage(name: "get_popup", signature: "o", types: addr surfaceGetPopupTypes[0])
  surfaceRequests[6] = WlMessage(name: "ack_configure", signature: "u", types: addr dummyTypes[0])
  surfaceRequests[7] = WlMessage(name: "destroy", signature: "", types: addr dummyTypes[0])
  surfaceRequests[8] = WlMessage(name: "set_layer", signature: "2u", types: addr dummyTypes[0])
  surfaceRequests[9] = WlMessage(name: "set_exclusive_edge", signature: "5u", types: addr dummyTypes[0])
  surfaceEvents[0] = WlMessage(name: "configure", signature: "uuu", types: addr dummyTypes[0])
  surfaceEvents[1] = WlMessage(name: "closed", signature: "", types: addr dummyTypes[0])
  zwlrLayerSurfaceInterface = WlInterface(name: "zwlr_layer_surface_v1", version: 5,
    methodCount: 10, methods: addr surfaceRequests[0],
    eventCount: 2, events: addr surfaceEvents[0])

proc ensureLayerShellTables*() =
  initLayerShellTables()

type
  ZwlrLayerSurfaceListener* = object
    configure*: proc(data: pointer; layer: ptr WlProxy; serial, width,
                     height: uint32) {.cdecl.}
    closed*: proc(data: pointer; layer: ptr WlProxy) {.cdecl.}

proc getLayerSurface*(shell, surface, output: ptr WlProxy; layer: uint32;
                      namespace: cstring): ptr WlProxy =
  initLayerShellTables()
  marshalConstructor(shell, 0, addr zwlrLayerSurfaceInterface,
    [argNewId(), argObject(surface), argObject(output), argUint(layer),
     argString(namespace)])

proc layerShellDestroy*(shell: ptr WlProxy) =
  marshal(shell, 1, [])

proc layerSurfaceSetSize*(layer: ptr WlProxy; width, height: uint32) =
  marshal(layer, 0, [argUint(width), argUint(height)])

proc layerSurfaceSetAnchor*(layer: ptr WlProxy; anchor: uint32) =
  marshal(layer, 1, [argUint(anchor)])

proc layerSurfaceSetExclusiveZone*(layer: ptr WlProxy; zone: cint) =
  marshal(layer, 2, [argInt(zone)])

proc layerSurfaceSetMargin*(layer: ptr WlProxy; top, right, bottom, left: cint) =
  marshal(layer, 3, [argInt(top), argInt(right), argInt(bottom), argInt(left)])

proc layerSurfaceSetKeyboardInteractivity*(layer: ptr WlProxy; mode: uint32) =
  marshal(layer, 4, [argUint(mode)])

proc layerSurfaceGetPopup*(layer, popup: ptr WlProxy) =
  ## Opcode 5 takes an existing xdg_popup object, no new_id.
  marshal(layer, 5, [argObject(popup)])

proc layerSurfaceAckConfigure*(layer: ptr WlProxy; serial: uint32) =
  marshal(layer, 6, [argUint(serial)])

proc layerSurfaceDestroy*(layer: ptr WlProxy) =
  marshal(layer, 7, [])
