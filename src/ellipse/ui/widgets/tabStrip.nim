import ./[context, button, linearContainers]

widget TabStrip(key: string, labels: openArray[string],
                selected: var int) -> WidgetNode {.category = "navigation", Region.}:
  ## segmented tab strip: one field-filled track (border outline,
  ## radius 5, concentric with the segments' own radius-3 corners
  ## at the 2px inset) holding segments inset by 2px, so the group
  ## reads as a single tab control instead of loose buttons. The active
  ## segment is solid accent with onAccent ink; inactive segments
  ## are flat (the track shows through) and lift on hover. Track
  ## paints enqueue before the segment buttons build, so the track
  ## sits behind them; the Row id carries the track bounds.
  ##
  ## Segments take equal container-fraction shares of the track
  ## width, floored at each label's natural width (narrow panes keep
  ## readable labels and overflow instead of clipping) and capped at
  ## 3x natural so shrink-to-fit ancestors measuring this strip do
  ## not balloon it to viewport width.
  emits Picked
  let trackId = widgetId(key)
  var tabs: seq[WidgetNode]
  var picked = -1
  if labels.len > 0:
    ## the Row region bounds are the content box inside its padding;
    ## extend the painted track area back over the 2px padding ring
    currentUi().gui.paint(trackId, fill(theme.field, 5,
      DrawArea(offsetX: -2, offsetY: -2, offsetWidth: 4, offsetHeight: 4)))
    currentUi().gui.paint(trackId, OutlineRoundedRect(
      roundedStroke: theme.border, cornerRadius: 5,
      area: DrawArea(offsetX: -1.5, offsetY: -1.5,
        offsetWidth: 3, offsetHeight: 3)))
  for index, label in labels:
    let tabId = childId(key, $index)
    let choice = index
    let isSelected = selected == index
    let naturalW = textWidth(label, controlTextSize) + 16
    let tab = Button(tabId, label, selected = isSelected,
      flat = not isSelected,
      width = fraction(1, labels.len),
      height = px(controlHeight - 4)):
      event Pressed:
        picked = choice
    tabs.add tab.withSizing(shrink = 1,
      limits = SizeLimits(min: px(naturalW), max: px(naturalW * 3)))
  if picked >= 0 and picked != selected:
    selected = picked
    emit Picked(id: widgetId(key), index: picked)
  Row(tabs, id = trackId, gap = 2'px,
    padding = if labels.len > 0: 2'px else: 0'px)
