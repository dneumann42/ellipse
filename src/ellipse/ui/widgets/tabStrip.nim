import ./[context, linearContainers]

const selectionSlide = tween(0.16'f32, EaseInOutCubic)

widget TabStrip(key: string, labels: openArray[string],
                selected: var int) -> WidgetNode {.category = "navigation", Region.}:
  ## Segments share the available width, with limits set by each label.
  ## One highlight travels behind the labels and follows the selected segment.
  emits Picked
  var ui = currentUi()
  let trackId = widgetId(key)
  var tabs: seq[WidgetNode]
  var segments: seq[tuple[id: WidgetId, state: InteractionState, textWidth: float32]]
  var picked = -1
  for index, label in labels:
    let tabId = childId(key, $index)
    registerFocus(tabId)
    ui.noteFocusStop(tabId)
    let state = ui.interactionOf(tabId)
    if state.activated: picked = index
    let labelWidth = textWidth(label, controlTextSize)
    segments.add (tabId, state, labelWidth)
    let naturalW = labelWidth + 16
    let tab = ui.build:
      box(tabId, id = tabId, width = fraction(1, labels.len),
        height = px(controlHeight - 4))
    tabs.add tab.withSizing(shrink = 1,
      limits = SizeLimits(min: px(naturalW), max: px(naturalW * 3)))
  if picked >= 0 and picked != selected:
    selected = picked
    emit Picked(id: trackId, index: picked)

  let active = if selected in 0 ..< segments.len: segments[selected].id
               else: WidgetId()
  let travelling = ui.animateBounds(trackId, active, selectionSlide)
  if labels.len > 0:
    # The row's bounds start inside its 2px padding ring.
    ui.gui.paint(trackId, fill(theme.field, 5,
      DrawArea(offsetX: -2, offsetY: -2, offsetWidth: 4, offsetHeight: 4)))
    ui.gui.paint(trackId, OutlineRoundedRect(
      roundedStroke: theme.border, cornerRadius: 5,
      area: DrawArea(offsetX: -1.5, offsetY: -1.5,
        offsetWidth: 3, offsetHeight: 3)))
    for segment in segments:
      if segment.id != active:
        ui.gui.paint(segment.id, fill(ui.controlFill(segment.id, false, flat = true)))
    if active != WidgetId():
      let state = segments[selected].state
      var accent = theme.accent
      if state.disabled:
        accent = withAlpha(accent, 0.45'f32)
      elif state.depressed:
        accent = shade(accent, 0.72'f32)
      if travelling.isSome:
        let area = travelling.get
        ui.gui.paint(trackId, fill(accent, area = localArea(area)))
        ui.gui.paint(trackId, outline(theme.border,
          localArea(rect(area.x + 0.5, area.y + 0.5, area.w - 1, area.h - 1))))
      else:
        ui.gui.paint(active, fill(accent))
        if not state.focused:
          ui.gui.paint(active, outline(theme.border))
    let track = ui.gui.widgetBounds(trackId)
    for index, segment in segments:
      let (tabId, state, labelWidth) = segment
      var ink = if state.disabled: theme.muted
                elif tabId == active: theme.onAccent else: theme.text
      if not state.disabled and travelling.isSome and track.isSome:
        let tab = ui.gui.widgetBounds(tabId)
        if tab.isSome:
          let highlight = travelling.get
          let left = tab.get.x - track.get.x + 8
          let right = left + labelWidth
          let overlap = min(right, highlight.x + highlight.w) - max(left, highlight.x)
          let coverage = clamp(overlap / max(1'f32, right - left), 0'f32, 1'f32)
          ink = lerp(theme.text, theme.onAccent, coverage)
      ui.gui.paint(tabId, textPaint(labels[index], controlTextSize, ink, insetArea(8, 0, 8, 0)))
      if state.focused:
        ui.gui.paint(tabId, outline(ui.controlBorder(tabId)))
  Row(tabs, id = trackId, gap = 2'px,
    padding = if labels.len > 0: 2'px else: 0'px)
