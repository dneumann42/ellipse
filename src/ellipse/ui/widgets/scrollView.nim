import ./[context, linearContainers, scrollbar]

## A scrollable viewport for arbitrary content of known height,
## built on the ScrollPanel mechanism (scroll window + scrollbar):
## wheel and scrollbar drags move the spring-backed position, and
## the content shifts by the shown offset. Safe inside modals
## (unlike a free-standing scroll area, whose replayed segment
## vanishes at layer >= 1): the window region replays its content
## at the current shift. The caller owns `position` and measures
## `contentHeight` (see markdownHeight for Markdown content), or
## passes -1 to auto-measure from the previous frame's layout.
## A negative `height` likewise follows the height the parent
## layout imposed last frame (for split-view panes).

type ScrollContent* = proc(): WidgetNode {.closure.}

widget ScrollView(id: WidgetId, width: float32, height: float32,
                  contentHeight: float32, position: var ScrollPosition,
                  content: ScrollContent) -> WidgetNode {.category = "scrolling", Region.}:
  let viewId = childId(id.widgetIdLabel, "viewport")
  let trackId = childId(id.widgetIdLabel, "track")
  let measured = if contentHeight < 0:
      currentUi().gui.runtime.markScrollAuto(
        currentUi().gui.runtime.currentRegion())
      currentUi().gui.runtime.regionContentHeight(viewId)
    else:
      contentHeight
  let effHeight = if height < 0:
      let imposed = widgetBounds(currentUi().gui.runtime.currentRegion())
      imposed.get(Rect()).h
    else:
      height
  let shown = scrollWindowOffset(viewId, trackId, measured, effHeight,
    position)
  let window = scrollWindow(viewId, width, effHeight, vec2(0, -shown)):
    content()
  let track = scrollBarNode(trackId, measured, effHeight, position)
  Row([window, track], id = id,
    width = px(width + ScrollbarWidth + ScrollbarGap),
    gap = px(ScrollbarGap), align = AlignStart)
