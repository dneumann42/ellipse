import chroma
import ./context

const
  DialogZ* = 100   ## modal dialogs
  PopoverZ* = 200  ## menus and dropdowns: above a dialog they live in
  TooltipZ* = 260  ## hover tips: above menus, below toasts
  ToastZ* = 300    ## notes over everything, pointer passes through

proc panelPaint*(ui: var WidgetUi; panelId: WidgetId; radius = 10'f32;
                 alpha = 1'f32) =
  ## alpha scales shadow/fill/border, so layers can fade in
  ui.gui.paint(panelId, PaintRoundedShadow(
    shadowFill: color(0, 0, 0, 0.32'f32 * alpha),
    shadowRadius: radius, shadowBlur: max(12'f32, radius),
    shadowOffset: vec2(0, 5)))
  ui.gui.paint(panelId, fill(withAlpha(ui.theme.panel, alpha), radius))
  ui.gui.paint(panelId, OutlineRoundedRect(
    roundedStroke: withAlpha(ui.theme.border, alpha),
    cornerRadius: radius, area: insetArea(0.5, 0.5, 0.5, 0.5)))

func panelIdOf*(key: WidgetId): WidgetId =
  widgetId(key.widgetIdLabel & "/panel")

proc popover*(ui: var WidgetUi; key, anchor: WidgetId; content: WidgetNode;
              point = AttachTopLeft; anchorPoint = AttachBottomLeft;
              offsetX = 0'f32; offsetY = 6'f32; z = PopoverZ;
              padding = 6'f32; radius = 10'f32; passThrough = false;
              presentation = OverlayPresentation(); title = "") =
  ## flips/shifts to stay in the window. `key` is the layer ui.inLayer
  ## tests against last frame's panel. passThrough: doesn't occlude beneath.
  let panelId = key.panelIdOf
  var resolvedPresentation = presentation
  when defined(linux):
    # An anchor belongs to the parent's Wayland client. Keep relative
    # popovers in that window so the anchor stays exact.
    if presentation.relative and
        ui.externalOverlays.swayPlacement(ui.gui.frameIndex).monitor.len == 0:
      resolvedPresentation.external = false
  if not resolvedPresentation.external and not passThrough and
      anchor != WidgetId() and ui.externalOverlays.enabled:
    # Anchored inside an external surface (e.g. a ComboBox inside an
    # external dialog): give the popover its own window, placed from the
    # anchor's position in that surface, instead of clipping it into the
    # surface window. Tooltips (passThrough) stay in-surface.
    if ui.gui.runtime.layout.surfaceOf(anchor) != WidgetId():
      resolvedPresentation = externalOverlay(presentation.onStatus)
  ## opaque on purpose: translucency over the damage-repainted canvas ghosts
  ui.panelPaint(panelId, radius = radius)
  ui.gui.floatLayer(LayerSpec[WidgetId](key: key, panelId: panelId,
    node: column([content], padding = px(padding)), anchor: anchor,
    point: point, anchorPoint: anchorPoint, offsetX: offsetX,
    offsetY: offsetY, z: z, passThrough: passThrough,
    presentation: resolvedPresentation, nativeTitle: title))

proc pressedOutside*(ui: var WidgetUi; layerKey: WidgetId;
                     anchors: varargs[WidgetId]): bool =
  if ui.externalOverlays.takeOverlayDismissal(layerKey).len > 0: return true
  if ui.externalOverlays.keyboardSurface == layerKey and ui.input.hasKey(Escape):
    return true
  let press = ui.input.pressed
  if press.isNone or ui.inLayer(layerKey, press.get): return false
  var anchorSurface = WidgetId()
  for anchor in anchors:
    anchorSurface = ui.gui.runtime.layout.surfaceOf(anchor)
    if anchorSurface != WidgetId(): break
  if ui.externalOverlays.inputSurface != WidgetId() and
      ui.externalOverlays.inputSurface != ui.gui.runtime.layout.surfaceOf(layerKey) and
      ui.externalOverlays.inputSurface != anchorSurface:
    return false
  for anchor in anchors:
    let bounds = ui.gui.widgetBounds(anchor)
    if bounds.isSome and bounds.get.contains(press.get): return false
  true

# ambient forwards
proc panelPaint*(panelId: WidgetId; radius = 10'f32; alpha = 1'f32) =
  currentUi().panelPaint(panelId, radius, alpha)

proc popover*(key, anchor: WidgetId; content: WidgetNode;
              point = AttachTopLeft; anchorPoint = AttachBottomLeft;
              offsetX = 0'f32; offsetY = 6'f32; z = PopoverZ;
              padding = 6'f32; radius = 10'f32; passThrough = false;
              presentation = OverlayPresentation(); title = "") =
  currentUi().popover(key, anchor, content, point, anchorPoint, offsetX,
                      offsetY, z, padding, radius, passThrough,
                      presentation, title)

proc pressedOutside*(layerKey: WidgetId;
                     anchors: varargs[WidgetId]): bool =
  currentUi().pressedOutside(layerKey, anchors)
