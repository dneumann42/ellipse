import std/[deques, math, options, tables]
import sdl3 except Rect
import ../overlays/[host, wire]
when defined(windows):
  import ../overlays/nativeStub
  export nativeStub.overlayMonitors
else:
  import ../overlays/native
  export native.overlayMonitors
import ../streaming/inputWire
import ./overlayState
import ./widgets/context


proc setStatus(entry: ExternalOverlayEntry; status: OverlayStatus) =
  entry.status = status
  if status.placement == OverlayPlacement.Failed: entry.dismissed = "external-error"

proc fail(entry: ExternalOverlayEntry; detail: string) =
  entry.setStatus(OverlayStatus(placement: OverlayPlacement.Failed, detail: detail))
  entry.process.stop()

proc surfaceMonitor(state: ExternalOverlayState; surface: WidgetId): OverlayMonitor =
  if surface == WidgetId(): return
  state.overlayMonitor(surface)

proc targetMonitor(state: ExternalOverlayState; layer: ExternalLayer; parent: Window;
                   displays: seq[OverlayMonitor]; swayMonitor: string): OverlayMonitor =
  if layer.presentation.relative:
    let nested = state.surfaceMonitor(layer.surface)
    if nested.id.len > 0: return nested
    when defined(linux):
      if swayMonitor.len > 0:
        let output = selectMonitor(displays, swayMonitor)
        if output.id.len > 0: return output
    result = parentMonitor(displays, parent)
  else:
    result = selectMonitor(displays, layer.presentation.monitor)

proc surfaceChainContains(ui: WidgetUi; key, root: WidgetId): bool =
  if root == WidgetId(): return false
  var current = key
  for _ in 0 ..< 16:
    if current == root: return true
    var next = WidgetId()
    for layer in ui.gui.runtime.layout.externalLayers:
      if layer.key == current:
        next = layer.surface
        break
    if next == WidgetId(): return false
    current = next
  current == root

proc retire(state: var ExternalOverlayState; entry: ExternalOverlayEntry; artist: Artist2D) =
  if entry.process.alive:
    entry.process.requestStop()
    state.retired.add entry.process
  if entry.canvas != nil: artist.destroyCanvas(entry.canvas)

proc renderExternalOverlays*(ui: var WidgetUi; artist: Artist2D; parent: Window = nil) =
  if not ui.externalOverlays.enabled: return
  let layers = ui.gui.runtime.layout.externalLayers
  var removed: seq[WidgetId]
  for key, entry in ui.externalOverlays.entries:
    var found = false
    for layer in layers:
      if layer.key == key:
        found = true
        break
    if not found:
      ui.externalOverlays.retire(entry, artist)
      removed.add key
  for key in removed:
    let entry = ui.externalOverlays.entries[key]
    ui.externalOverlays.entries.del(key)
    if entry.onStatus != nil and entry.status.placement notin {OverlayPlacement.Failed, OverlayPlacement.Closed}:
      entry.onStatus(OverlayStatus(placement: OverlayPlacement.Closed))
      ui.gui.invalidateAll()
  let displaysChanged = ui.externalOverlays.displaysChanged
  ui.externalOverlays.displaysChanged = false
  if displaysChanged: ui.externalOverlays.workAreas.clear()
  var displays: Option[seq[OverlayMonitor]]
  for layer in layers:
    let presentation = layer.presentation
    var entry = ui.externalOverlays.entries.getOrDefault(layer.key)
    when defined(linux):
      let needsParentPlacement = entry == nil or not entry.configured or displaysChanged or
        (not layer.modal and not presentation.windowed and layer.surface == WidgetId())
      let sway = if presentation.relative and needsParentPlacement:
                   ui.externalOverlays.swayPlacement(ui.gui.frameIndex)
                 else: SwayGeometry()
      let swayMonitor = sway.monitor
    else:
      let swayMonitor = ""
    if entry == nil:
      entry = ExternalOverlayEntry(status: OverlayStatus(placement: OverlayPlacement.Pending),
        onStatus: presentation.onStatus, dirty: true, lastPointer: vec2(-1, -1),
        requestedMonitor: presentation.monitor)
      if layer.key in ui.externalOverlays.queuedActions:
        entry.windowActions = move(ui.externalOverlays.queuedActions[layer.key])
        ui.externalOverlays.queuedActions.del(layer.key)
      if displays.isNone: displays = some(overlayMonitors())
      entry.monitor = targetMonitor(ui.externalOverlays, layer, parent, displays.get, swayMonitor)
      ui.externalOverlays.entries[layer.key] = entry
      ui.gui.requestFrame()
      if entry.monitor.id.len == 0:
        entry.fail("The requested overlay monitor is unavailable")
    elif (entry.requestedMonitor != presentation.monitor or
          (entry.configured and (entry.spec.passThrough != layer.passThrough or entry.spec.modal != layer.modal))) and
        entry.status.placement notin {OverlayPlacement.Failed, OverlayPlacement.Closed}:
      ui.externalOverlays.retire(entry, artist)
      entry.canvas = nil
      entry.process = nil
      if displays.isNone: displays = some(overlayMonitors())
      entry.monitor = targetMonitor(ui.externalOverlays, layer, parent, displays.get, swayMonitor)
      entry.requestedMonitor = presentation.monitor
      entry.configured = false
      entry.status = OverlayStatus(placement: OverlayPlacement.Pending)
      if entry.monitor.id.len == 0:
        entry.fail("The requested overlay monitor is unavailable")
        ui.gui.requestFrame()
    if entry.status.placement in {OverlayPlacement.Failed, OverlayPlacement.Closed}: continue
    if displaysChanged:
      if displays.isNone: displays = some(overlayMonitors())
      var nextMonitor = if presentation.windowed:
                          selectMonitor(displays.get, entry.monitor.id)
                        else: OverlayMonitor()
      if nextMonitor.id.len == 0:
        nextMonitor = targetMonitor(ui.externalOverlays, layer, parent, displays.get, swayMonitor)
      if entry.monitor.id != nextMonitor.id:
        ui.externalOverlays.retire(entry, artist)
        entry.canvas = nil
        entry.process = nil
        entry.configured = false
      entry.monitor = nextMonitor
      if entry.monitor.id.len == 0:
        entry.fail("The overlay monitor was disconnected")
        ui.gui.requestFrame()
        continue
      entry.dirty = true
    if displays.isSome:
      ui.externalOverlays.monitors = displays.get
    var placementMonitor = entry.monitor
    if presentation.fullscreen or (entry.configured and entry.spec.fullscreen):
      placementMonitor = ui.externalOverlays.overlayMonitor(layer.key)
    elif entry.configured and (layer.modal or presentation.windowed):
      let previousMonitor = selectMonitor(ui.externalOverlays.monitors, entry.spec.monitor)
      if previousMonitor.id.len > 0:
        placementMonitor = previousMonitor
    let bounds = layer.panel
    if not (bounds.w > 0 and bounds.w <= 8192 and bounds.h > 0 and bounds.h <= 8192):
      entry.fail("The external overlay has invalid dimensions")
      ui.gui.requestFrame()
      continue
    let (w, h) = placementMonitor.nativeSize(bounds.w, bounds.h)
    var spec = OverlayWindowSpec(monitor: placementMonitor.id, title: layer.nativeTitle,
      x: presentation.x, y: presentation.y, width: w, height: h,
      requireExact: presentation.requireExact, modal: layer.modal, passThrough: layer.passThrough,
      windowed: presentation.windowed, resizable: presentation.resizable,
      onTop: presentation.onTop, fullscreen: presentation.fullscreen)
    if presentation.dragHandle != WidgetId():
      let handle = ui.gui.widgetBounds(presentation.dragHandle)
      if handle.isSome and handle.get.w > 0:
        let title = handle.get
        spec.drag = OverlayDragArea(left: int32(ceil(title.x - bounds.x)),
          top: int32(ceil(title.y - bounds.y)),
          right: int32(ceil(bounds.x + bounds.w - title.x - title.w)),
          height: int32(floor(title.h)))
    if presentation.fullscreen:
      ## fill the usable work area, not the whole output: a top bar /
      ## panel (Sway bar, GNOME panel) must stay visible. Query is
      ## cached per monitor (no polling); Sway workspace rect via IPC.
      let wa = ui.externalOverlays.workArea(placementMonitor)
      spec.x = wa.x
      spec.y = wa.y
      spec.width = wa.w
      spec.height = wa.h
    elif presentation.relative:
      let monitor = placementMonitor
      # A compositor without a cross-client parent relationship can still
      # center a layer on the parent's output.
      spec.x = (monitor.width - w) div 2
      spec.y = (monitor.height - h) div 2
      let surfaceEntry = if layer.surface != WidgetId() and not layer.modal:
                           ui.externalOverlays.entries.getOrDefault(layer.surface)
                         else: nil
      if (layer.modal or presentation.windowed) and entry.configured and
          entry.spec.width > 0:
        ## Dialogs and undocked panes stay where they were placed: the
        ## parent window moving does not drag them along. Only anchored
        ## popovers (combo/multiselect/menu) follow their anchor below.
        spec.x = entry.spec.x
        spec.y = entry.spec.y
        spec.parentHandle = entry.spec.parentHandle
        spec.preferLayer = entry.spec.preferLayer
      elif surfaceEntry != nil and surfaceEntry.spec.width > 0:
        # Own window anchored inside another external surface: place it from
        # that surface window's origin plus the anchor offset within it.
        # The surface is a different client, so xdg-foreign parenting does
        # not apply; layer-shell (or the platform window manager) places it.
        var surfaceMonitor = selectMonitor(ui.externalOverlays.monitors, surfaceEntry.spec.monitor)
        if surfaceMonitor.id.len == 0: surfaceMonitor = surfaceEntry.monitor
        let factor = if surfaceMonitor.units == OverlayMonitorUnits.PhysicalPixels:
                       max(1'f32, surfaceMonitor.scale)
                     else: 1'f32
        var surfX = surfaceMonitor.x + surfaceEntry.spec.x - monitor.x
        var surfY = surfaceMonitor.y + surfaceEntry.spec.y - monitor.y
        when defined(linux):
          ## The surface window may have been dragged away from its
          ## requested spec position: anchor popovers to where it
          ## actually is (Sway tree geometry by helper pid).
          if surfaceEntry.process != nil and surfaceEntry.process.pid > 0:
            let geo = ui.externalOverlays.swaySurfaceGeometry(
              surfaceEntry.process.pid, surfaceEntry.spec.title,
              ui.gui.frameIndex)
            if geo.monitor.len > 0 and geo.monitor == monitor.id:
              surfX = geo.x - monitor.x
              surfY = geo.y - monitor.y
        spec.x = clamp(surfX +
          int32(round(layer.parentPosition.x * factor)), 0'i32, max(0'i32, monitor.width - w))
        spec.y = clamp(surfY +
          int32(round(layer.parentPosition.y * factor)), 0'i32, max(0'i32, monitor.height - h))
        when defined(linux):
          spec.preferLayer = true
      else:
        spec.parentHandle = nativeParentHandle(parent)
        when defined(linux):
          if sway.monitor == monitor.id:
            let offset = if layer.modal: vec2((sway.width - w).float32 / 2, (sway.height - h).float32 / 2)
                         else: layer.parentPosition
            spec.x = clamp(sway.x - monitor.x + int32(round(offset.x)), 0'i32, max(0'i32, monitor.width - w))
            spec.y = clamp(sway.y - monitor.y + int32(round(offset.y)), 0'i32, max(0'i32, monitor.height - h))
            spec.preferLayer = true
        when defined(windows):
          var x, y, width, height: cint
          if getWindowPosition(parent, x, y) and getWindowSize(parent, width, height):
            let factor = if monitor.units == OverlayMonitorUnits.PhysicalPixels:
                           max(1'f32, monitor.scale) else: 1'f32
            let offset = if layer.modal: vec2((width - w).float32 / 2, (height - h).float32 / 2)
                         elif presentation.anchored: layer.parentPosition * factor
                         else: layer.parentPosition
            spec.x = clamp(x - monitor.x + int32(round(offset.x)), 0'i32, max(0'i32, monitor.width - w))
            spec.y = clamp(y - monitor.y + int32(round(offset.y)), 0'i32, max(0'i32, monitor.height - h))
    if presentation.windowed and presentation.resizable and not presentation.fullscreen and
        entry.configured and not entry.spec.fullscreen:
      # The spec is a placement request. Native user resizes only change
      # the panel and texture size, even if the window moved since opening.
      spec.x = entry.spec.x
      spec.y = entry.spec.y
      spec.width = entry.spec.width
      spec.height = entry.spec.height
    if not presentation.fullscreen and
        (presentation.anchored or (entry.configured and placementMonitor.id != entry.monitor.id)):
      # Fit the normal window when restoring on a different display, which
      # may be smaller than the monitor the original geometry came from.
      spec.width = min(spec.width, placementMonitor.width)
      spec.height = min(spec.height, placementMonitor.height)
      spec.x = clamp(spec.x, 0'i32, max(0'i32, placementMonitor.width - spec.width))
      spec.y = clamp(spec.y, 0'i32, max(0'i32, placementMonitor.height - spec.height))
    if not overlayFits(placementMonitor, spec):
      entry.fail("The external overlay does not fit at the requested monitor coordinates")
      ui.gui.requestFrame()
      continue
    let scale = max(1'f32, ui.externalOverlays.overlayMonitor(layer.key).scale)
    let pw = int(ceil(bounds.w * scale))
    let ph = int(ceil(bounds.h * scale))
    if pw <= 0 or ph <= 0 or ph > MaxOverlayPixels div pw:
      entry.fail("The external overlay frame exceeds the supported size")
      ui.gui.requestFrame()
      continue
    let configure = not entry.configured or entry.spec != spec or
      (displaysChanged and not presentation.windowed)
    entry.dirty = entry.dirty or configure or ui.gui.runtime.externalNeedsPaint(bounds)
    if entry.process == nil:
      entry.process = launchOverlay()
      ui.gui.requestFrame()
    while entry.windowActions.len > 0 and entry.process.alive:
      entry.process.queueWindowAction(entry.windowActions[0])
      entry.windowActions.delete(0)
      ui.gui.requestFrame()
    if not entry.process.alive or not entry.dirty: continue
    if entry.process.frameQueued: continue
    try:
      if entry.canvas == nil:
        entry.canvas = artist.createCanvas(pw, ph)
      else:
        artist.resize(entry.canvas, pw, ph)
      artist.beginCanvasFrame(entry.canvas, ui.theme.panel, bounds.wh, bounds.xy)
      try:
        ui.gui.runtime.replayExternal(artist, layer)
      except CatchableError:
        artist.cancelFrame()
        raise
      if artist.endFrame():
        let pixels = artist.readPixels(entry.canvas)
        let bytes = cast[ptr UncheckedArray[byte]](unsafeAddr pixels[0])
        entry.process.queueFrame(spec, configure,
          framePacket(pw, ph, bytes.toOpenArray(0, pw * ph * 4 - 1)))
        entry.spec = spec
        entry.configured = true
        entry.dirty = false
    except CatchableError as error:
      entry.fail(error.msg)
      ui.gui.requestFrame()

proc pollExternalOverlays*(ui: var WidgetUi; input: var WidgetInput;
                           parentPointerChanged = false): bool =
  if not ui.externalOverlays.enabled: return false
  var retired: seq[OverlayProcess]
  for process in ui.externalOverlays.retired:
    process.poll()
    if process.alive: retired.add process
  ui.externalOverlays.retired = move(retired)
  var callbacks: seq[tuple[call: proc(status: OverlayStatus) {.closure.}, status: OverlayStatus]]
  var selected = WidgetId()
  let parentPressed = input.pressedButton != PointerButton.None
  let parentKeys = input.keys.len != 0 or input.released.len != 0
  let modal = ui.gui.topModalKey
  let modalSurface = ui.gui.runtime.layout.surfaceOf(modal)
  if parentPressed or parentKeys:
    ui.externalOverlays.keyboardSurface = WidgetId()
  for key, entry in ui.externalOverlays.entries.mpairs:
    let process = entry.process
    if process != nil:
      process.poll()
      if not process.alive or process.status.placement != OverlayPlacement.Pending:
        if entry.status.placement notin {OverlayPlacement.Failed, OverlayPlacement.Closed} and process.status != entry.status:
          var anchorSurface = WidgetId()
          for layer in ui.gui.runtime.layout.externalLayers:
            if layer.key == key:
              anchorSurface = layer.surface
              break
          if process.dismissReason == "backdrop" and anchorSurface != WidgetId() and
              ui.externalOverlays.keyboardSurface == anchorSurface:
            # Focus came back to the anchor surface itself (e.g. the dialog
            # kept keyboard focus while this popover mapped): spurious
            # dismissal. Resurrect the entry so the renderer relaunches.
            entry.process = nil
            entry.configured = false
            entry.dirty = true
            entry.status = OverlayStatus(placement: OverlayPlacement.Pending)
          else:
            entry.setStatus(process.status)
            if process.dismissReason.len > 0: entry.dismissed = process.dismissReason
      if process.focus.isSome:
        if process.focus.get: ui.externalOverlays.keyboardSurface = key
        elif ui.externalOverlays.keyboardSurface == key:
          ui.externalOverlays.keyboardSurface = WidgetId()
        process.focus = none(bool)
        result = true
      if process.inputs.len > 0 and process.alive:
        if modal != WidgetId() and modalSurface != key and
            not surfaceChainContains(ui, key, modalSurface):
          process.inputs.clear()
        elif not parentPressed and not parentKeys and selected == WidgetId():
          selected = key
      if not process.alive and ui.externalOverlays.keyboardSurface == key:
        ui.externalOverlays.keyboardSurface = WidgetId()
      if entry.dirty and not process.frameQueued and process.alive: result = true
    if entry.status != entry.reported:
      result = true
      if entry.status.monitor != entry.reported.monitor:
        entry.dirty = true
      if entry.onStatus == nil and entry.status.placement == entry.reported.placement and
          entry.status.detail == entry.reported.detail:
        ui.gui.runtime.invalidateLayerOwner(key)
      else:
        ui.gui.invalidateAll()
      entry.reported = entry.status
      if entry.onStatus != nil: callbacks.add (entry.onStatus, entry.status)
  if selected != WidgetId():
    let entry = ui.externalOverlays.entries[selected]
    let panel = ui.gui.runtime.layout.surfaceBounds(selected)
    if panel.w > 0 and panel.h > 0:
      ## drain every queued batch this frame (wheel bursts, fast drags):
      ## one-batch-per-frame starved input whenever presenting lagged
      var local: WidgetInput
      var keyBatch = false
      while entry.process.inputs.len > 0:
        let batch = entry.process.inputs.popFirst()
        local.mergeInput(batch)
        if batch.keys.len > 0 or batch.released.len > 0 or batch.hasPressed:
          keyBatch = true
      local.pointer = panel.xy + local.pointer * panel.wh
      if local.pressed.isSome: local.pressed = some(panel.xy + local.pressed.get * panel.wh)
      if local.pointerReleased.isSome:
        local.pointerReleased = some(panel.xy + local.pointerReleased.get * panel.wh)
      if keyBatch:
        ui.externalOverlays.keyboardSurface = selected
      elif ui.externalOverlays.keyboardSurface != selected:
        local.keys.setLen(0)
        local.released.setLen(0)
      input = move(local)
      entry.lastPointer = input.pointer
      entry.held = input.held
      entry.middleHeld = input.middleHeld
      ui.externalOverlays.inputSurface = selected
  elif ui.externalOverlays.inputSurface != WidgetId() and not parentPointerChanged and
      not parentPressed and not parentKeys:
    let entry = ui.externalOverlays.entries.getOrDefault(ui.externalOverlays.inputSurface)
    if entry != nil and entry.process.alive:
      input.pointer = entry.lastPointer
      input.pointerOutside = false
      input.held = entry.held
      input.middleHeld = entry.middleHeld
    else:
      ui.externalOverlays.inputSurface = WidgetId()
  else:
    ui.externalOverlays.inputSurface = WidgetId()
  if modalSurface != WidgetId() and ui.externalOverlays.inputSurface != modalSurface and
      not surfaceChainContains(ui, ui.externalOverlays.inputSurface, modalSurface):
    input.keys.setLen(0)
    input.released.setLen(0)
  let surface = ui.externalOverlays.inputSurface
  if surface != WidgetId() and ui.externalOverlays.entries.hasKey(surface):
    let entry = ui.externalOverlays.entries[surface]
    if entry.process.alive:
      entry.process.queueCursor(ord(ui.gui.runtime.cursorAt(input.pointer, surface)))
  for callback in callbacks:
    callback.call(callback.status)
