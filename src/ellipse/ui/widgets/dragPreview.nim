import ./[context, popover]

type DragPreview* = object
  label: string
  position: Animated[Vec2]
  opacity: Animated[float32]
  surface: WidgetId
  active: bool

func dragMoved*(origin, point: Vec2): bool =
  abs(point.x - origin.x) + abs(point.y - origin.y) >= 6'f32

proc drawDragPreview*(ui: var WidgetUi; key: string; state: var DragPreview;
                      label: string; origin, point: Vec2; active: bool) =
  ## The preview eases behind the pointer. Hit testing uses the raw input.
  if active and not state.active:
    state.label = label
    state.position = initAnimated(origin, damp(42, epsilon = 0.2'f32))
    state.opacity = initAnimated(0'f32, damp(34))
  state.active = active
  if not state.opacity.initialized: return
  if active: state.surface = ui.externalOverlays.inputSurface
  let alpha = ui.animStep(state.opacity, if active: 1'f32 else: 0'f32)
  if alpha <= 0 and not active:
    state = DragPreview()
    return
  let position = if active: ui.animStep(state.position, point) else: state.position.value
  let surface = ui.gui.runtime.layout.surfaceBounds(state.surface)
  let previewId = widgetId(key)
  let theme = ui.theme
  let node = ui.build:
    box(previewId, id = previewId, width = px(ui.font.textWidth(state.label, 14) + 20),
        height = 26'px):
      fill(withAlpha(theme.panel, alpha * 0.96'f32), 5)
      outline(withAlpha(theme.accent, alpha))
      ui.textPaint(state.label, 14, withAlpha(theme.text, alpha))
  ui.gui.floatLayer(LayerSpec[WidgetId](key: previewId, node: node,
    anchor: state.surface, point: AttachTopLeft, anchorPoint: AttachTopLeft,
    offsetX: position.x - surface.x + 12, offsetY: position.y - surface.y + 10,
    z: TooltipZ + 1, passThrough: true))
