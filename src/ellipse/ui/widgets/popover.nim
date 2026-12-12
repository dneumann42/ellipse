## Floating panels attached to a widget, on the layout's floated layers
## (`LayerSpec`): the base of menus, dropdowns, dialogs and toasts.

import chroma
import ./context

const
  DialogZ* = 100   ## modal dialogs
  PopoverZ* = 200  ## menus and dropdowns: above a dialog they live in
  ToastZ* = 300    ## notes over everything, pointer passes through

proc panelPaint*(ui: var WidgetUi; panelId: WidgetId; radius = 10'f32;
                 alpha = 1'f32) =
  ## Panel shadow, fill and border, all scaled by `alpha` (1 = fully
  ## shown) so layers can fade in instead of popping.
  ui.gui.paint(panelId, PaintRoundedRect(
    roundedFill: color(0, 0, 0, 0.30'f32 * alpha),
    radius: radius, area: DrawArea(offsetY: 5)))
  ui.gui.paint(panelId, fill(withAlpha(ui.theme.panel, alpha), radius))
  ui.gui.paint(panelId, OutlineRoundedRect(
    roundedStroke: withAlpha(ui.theme.border, alpha),
    cornerRadius: radius, area: insetArea(0.5, 0.5, 0.5, 0.5)))

func panelIdOf*(key: WidgetId): WidgetId =
  widgetId(key.widgetIdLabel & "/panel")

proc popover*(ui: var WidgetUi; key, anchor: WidgetId; content: WidgetNode;
              point = AttachTopLeft; anchorPoint = AttachBottomLeft;
              offsetX = 0'f32; offsetY = 6'f32; z = PopoverZ;
              padding = 6'f32) =
  ## Floats `content` in a panel whose `point` meets the anchor's
  ## `anchorPoint`. It flips to the other side of the anchor, then shifts,
  ## to stay inside the window. `key` names the layer: `ui.inLayer(key, p)`
  ## tests a point against last frame's panel.
  let panelId = key.panelIdOf
  ui.panelPaint(panelId, alpha = ui.fadeIn(panelId, 0.12'f32))
  ui.gui.floatLayer(LayerSpec[WidgetId](key: key, panelId: panelId,
    node: column([content], padding = px(padding)), anchor: anchor,
    point: point, anchorPoint: anchorPoint, offsetX: offsetX,
    offsetY: offsetY, z: z))

proc pressedOutside*(ui: var WidgetUi; layerKey: WidgetId;
                     anchors: varargs[WidgetId]): bool =
  let press = ui.input.pressed
  if press.isNone or ui.inLayer(layerKey, press.get): return false
  for anchor in anchors:
    let bounds = ui.gui.widgetBounds(anchor)
    if bounds.isSome and bounds.get.contains(press.get): return false
  true
