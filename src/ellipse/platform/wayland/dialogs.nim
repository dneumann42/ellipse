## Cross-process dialog parenting: import the opener toplevel
## through xdg-foreign v2 and mark this window modal through
## xdg-dialog v1. Ports the old ellipse platform/wayland/dialog_parent.c
## (SDL exported every toplevel and published the handle as a window
## property; the opener passes it over). The imported/dialog proxies
## are process-lifetime by design: the parent association must outlive
## this call, exactly like the old C statics it replaces. Callers pass
## raw proxies from SDL own display (see overlays/native.nim for how
## to read surface/display properties); sway ignores xdg-dialog modal
## hints it does not implement, the foreign parenting still applies.

import ../../wayland/protocol/[xdgForeign, xdgDialog]

type
  DialogGlobals = object
    importer: ptr WlProxy
    wmDialog: ptr WlProxy

var registryListener: WlRegistryListener

proc onGlobal(data: pointer; registry: ptr WlProxy; name: uint32;
              iface: cstring; version: uint32) {.cdecl.} =
  let g = cast[ptr DialogGlobals](data)
  if iface == nil or g == nil: return
  if $iface == "zxdg_importer_v2" and g.importer == nil:
    g.importer = bindGlobal(registry, name, addr zxdgImporterV2Interface, 1)
  elif $iface == "xdg_wm_dialog_v1" and g.wmDialog == nil:
    g.wmDialog = bindGlobal(registry, name, addr xdgWmDialogV1Interface, 1)

proc onRemove(data: pointer; registry: ptr WlProxy; name: uint32) {.cdecl.} =
  discard

registryListener = WlRegistryListener(global: onGlobal, globalRemove: onRemove)

proc noopDestroyed(data: pointer; proxy: ptr WlProxy) {.cdecl.} =
  discard

proc attachDialogParent*(display: ptr WlDisplay; surface: ptr WlProxy;
                         toplevel: ptr WlProxy; handle: string;
                         modal: bool): bool =
  ## True when either association was applied. toplevel may be nil
  ## (layer surfaces have none); handle may be empty (modal only).
  if display == nil or surface == nil: return false
  ensureCoreTables()
  xdgForeign.ensureTables()
  xdgDialog.ensureTables()
  var g: DialogGlobals
  let registry = displayRegistry(display)
  if registry == nil: return false
  if not addListener(registry, addr registryListener, addr g):
    destroyProxy(registry)
    return false
  discard displayRoundtrip(display)
  if g.importer != nil and handle.len > 0:
    let imported = zxdgImporterV2ImportToplevel(g.importer, handle.cstring)
    if imported != nil:
      var listener = ZxdgImportedV2Listener(destroyed: noopDestroyed)
      discard addListener(imported, addr listener, nil)
      zxdgImportedV2SetParentOf(imported, surface)
      result = true
  if modal and g.wmDialog != nil and toplevel != nil:
    let dialog = xdgWmDialogV1GetXdgDialog(g.wmDialog, toplevel)
    if dialog != nil:
      xdgDialogV1SetModal(dialog)
      result = true
  destroyProxy(registry)
  discard flushDisplay(display)
