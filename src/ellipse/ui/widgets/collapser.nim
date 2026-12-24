import ./[context, linearContainers]

type CollapserBody* = proc(): WidgetNode {.closure.}

widget Collapser(id: WidgetId, title: string, open: var bool,
                 width = 250'f32,
                 body: CollapserBody) -> WidgetNode {.category = "controls", Focusable, Region.}:
  ## Collapsible section: header bar (id) toggles `open`, body builds
  ## only while open. Header icon is the same filled PaintTriangle the
  ## ComboBox trigger uses (Down when open, Right when closed), drawn
  ## in a point DrawArea centred on the header height (y: 0.5) so it
  ## stays vertically aligned regardless of text metrics. Header fill
  ## is panel tinted toward accent - deliberately different from the
  ## field fill ComboBox/Button use, so a collapser never reads as a
  ## dropdown.
  emits Toggled
  if activated(id):
    open = not open
    emit Toggled(id: id, on: open)
  let vst = visualState(id)
  let ink = if vst == WidgetState.Disabled: theme.muted
            elif vst == WidgetState.Depressed: shade(theme.text, 0.72'f32)
            else: theme.text
  let base = lerp(theme.panel, theme.accent, 0.14'f32)
  let fillTarget = if vst == WidgetState.Disabled: withAlpha(base, 0.45'f32)
                   elif vst == WidgetState.Depressed: shade(base, 0.72'f32)
                   elif vst == WidgetState.Hovered: lerp(base, theme.accent, 0.12'f32)
                   else: base
  let headerFill = animColor(widgetId(id.widgetIdLabel & "/fill"),
                             fillTarget, parent = id)
  let header = currentUi().gui.build:
    box(id, id = id, width = px(width), height = px(ControlHeight), shrink = 0):
      fill(headerFill)
      outline(controlBorder(id))
      textPaint(title, ControlTextSize, ink, insetArea(24, 0, 8, 0))
      PaintTriangle(corners: (if open: [vec2(0, 0), vec2(1, 0), vec2(0.5, 1)]
                               else: [vec2(0, 0), vec2(0, 1), vec2(1, 0.5)]),
                    triangleColor: theme.muted,
                    area: DrawArea(y: 0.5, width: 0, height: 0, offsetX: 10,
                                   offsetY: -3, offsetWidth: 8, offsetHeight: 6))
  var children = @[header]
  if open and body != nil:
    children.add body()
  Column(children, gap = 4'px, align = AlignStart)
