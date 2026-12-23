## xdg-foreign v2 exporter: publish this surface handle so another
## client can import it as a parent (see dialogs.nim; the existing
## foreignParent importer is the receiving side). The exported
## object must stay alive for the handle to remain importable, so
## ForeignExport owns it until close. SDL Wayland driver also
## exports toplevels itself (the handle overlays/native.nim reads);
## this is the explicit path for surfaces SDL does not export.

import ../../wayland/protocol/xdgForeign

type
  ForeignExport* = ref object
    display: ptr WlDisplay
    registry: ptr WlProxy
    exporter: ptr WlProxy
    exported: ptr WlProxy
    handleStr: string
    handleListener: ZxdgExportedV2Listener

proc onHandle(data: pointer; proxy: ptr WlProxy; handle: cstring) {.cdecl.} =
  let e = cast[ForeignExport](data)
  if e != nil and handle != nil: e.handleStr = $handle

type Stage = object
  exporter: ptr WlProxy

proc onGlobal(data: pointer; registry: ptr WlProxy; name: uint32;
              iface: cstring; version: uint32) {.cdecl.} =
  let s = cast[ptr Stage](data)
  if iface == nil or s == nil or s.exporter != nil: return
  if $iface == "zxdg_exporter_v2":
    s.exporter = bindGlobal(registry, name, addr zxdgExporterV2Interface,
                           min(version, 2'u32))

proc onGlobalRemove(data: pointer; registry: ptr WlProxy;
                    name: uint32) {.cdecl.} =
  discard

proc newForeignExport*(display: ptr WlDisplay;
                       surface: ptr WlProxy): ForeignExport =
  if display == nil or surface == nil: return nil
  ensureCoreTables()
  xdgForeign.ensureTables()
  result = ForeignExport(display: display)
  let e = result
  e.handleListener = ZxdgExportedV2Listener(handle: onHandle)
  var st: Stage
  var listener = WlRegistryListener(global: onGlobal,
                                    globalRemove: onGlobalRemove)
  e.registry = displayRegistry(display)
  if e.registry == nil: return nil
  if not addListener(e.registry, addr listener, addr st):
    destroyProxy(e.registry)
    return nil
  discard displayRoundtrip(display)
  discard displayRoundtrip(display)
  if st.exporter == nil:
    destroyProxy(e.registry)
    return nil
  e.exporter = st.exporter
  e.exported = zxdgExporterV2ExportToplevel(e.exporter, surface)
  if e.exported == nil: return nil
  discard addListener(e.exported, addr e.handleListener, cast[pointer](e))
  discard displayRoundtrip(display)

proc handle*(e: ForeignExport): string {.inline.} =
  if e == nil: "" else: e.handleStr

proc close*(e: ForeignExport) =
  if e == nil: return
  if e.exported != nil:
    zxdgExportedV2Destroy(e.exported)
    destroyProxy(e.exported)
    e.exported = nil
  if e.exporter != nil:
    zxdgExporterV2Destroy(e.exporter)
    destroyProxy(e.exporter)
    e.exporter = nil
  if e.registry != nil:
    destroyProxy(e.registry)
    e.registry = nil
