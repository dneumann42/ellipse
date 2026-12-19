## Import an SDL-exported toplevel and associate a separate Wayland client
## with it before the child submits its first buffer.

import ../../wayland/client

type
  Importer = object
    proxy: ptr WlProxy

var
  importerInterface, importedInterface: WlInterface
  importerRequests, importedRequests: array[2, WlMessage]
  importedEvents: array[1, WlMessage]
  importTypes, parentTypes: array[2, ptr WlInterface]
  emptyTypes: array[1, ptr WlInterface]

proc onGlobal(data: pointer; registry: ptr WlProxy; name: uint32;
              iface: cstring; version: uint32) {.cdecl.} =
  let importer = cast[ptr Importer](data)
  if iface != nil and $iface == "zxdg_importer_v2" and importer.proxy == nil:
    importer.proxy = bindGlobal(registry, name, addr importerInterface, 1)

proc onRemove(data: pointer; registry: ptr WlProxy; name: uint32) {.cdecl.} =
  discard

proc onParentDestroyed(data: pointer; imported: ptr WlProxy) {.cdecl.} =
  discard

var registryListener = WlRegistryListener(global: onGlobal, globalRemove: onRemove)
var importedListener = onParentDestroyed

proc importParent*(display: ptr WlDisplay; surface: ptr WlProxy;
                   handle: string): ptr WlProxy =
  if display == nil or surface == nil or handle.len == 0: return nil
  ensureCoreTables()
  importTypes[0] = addr importedInterface
  parentTypes[0] = addr wlSurfaceInterface
  let destroy = WlMessage(name: "destroy", signature: "", types: addr emptyTypes[0])
  importerRequests = [destroy, WlMessage(name: "import_toplevel", signature: "ns",
    types: addr importTypes[0])]
  importedRequests = [destroy, WlMessage(name: "set_parent_of", signature: "o",
    types: addr parentTypes[0])]
  importedEvents[0] = WlMessage(name: "destroyed", signature: "", types: addr emptyTypes[0])
  importerInterface = WlInterface(name: "zxdg_importer_v2", version: 1,
    methodCount: 2, methods: addr importerRequests[0])
  importedInterface = WlInterface(name: "zxdg_imported_v2", version: 1,
    methodCount: 2, methods: addr importedRequests[0],
    eventCount: 1, events: addr importedEvents[0])

  var importer: Importer
  let registry = displayRegistry(display)
  defer: destroyProxy(registry)
  defer:
    if importer.proxy != nil:
      marshal(importer.proxy, 0, [])
      destroyProxy(importer.proxy)
  if not addListener(registry, addr registryListener, addr importer) or
      not displayRoundtrip(display) or importer.proxy == nil: return nil
  result = marshalConstructor(importer.proxy, 1, addr importedInterface,
    [argNewId(), argString(handle.cstring)])
  if result != nil:
    discard addListener(result, addr importedListener, nil)
    marshal(result, 1, [argObject(surface)])
