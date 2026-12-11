## Floating panels attached to a widget, on the layout's floated layers
## (`LayerSpec`): the base of menus, dropdowns, dialogs and toasts.

import chroma
import ./context

const
  DialogZ* = 100   ## modal dialogs
  PopoverZ* = 200  ## menus and dropdowns: above a dialog they live in
  ToastZ* = 300    ## notes over everything, pointer passes through

proc panelPaint*(ui: var WidgetUi; panelId: WidgetId; radius = 10'f32) =
  ui.gui.paint(panelId, PaintRoundedRect(roundedFill: color(0, 0, 0, 0.30),
    radius: radius, area: DrawArea(offsetY: 5)))
  ui.gui.paint(panelId, fill(ui.theme.panel, radius))
  ui.gui.paint(panelId, OutlineRoundedRect(roundedStroke: ui.theme.border,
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
  ui.panelPaint(panelId)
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
