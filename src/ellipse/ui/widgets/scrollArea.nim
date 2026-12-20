import std/hashes
import ./[context, scrollbar]

widget ScrollTrack(key: string, position: var ScrollPosition,
                   height: float32) -> WidgetNode {.category = "scrolling", Region.}:
  let view = widgetId(key)
  let trackId = childId(key, "track")
  rt.note(ScrollRead, view)
  rt.configureScrollTrack(view, trackId)
  rt.syncScroll(view, position)
  let metrics = rt.scrollMetrics(view)
  scrollBarNode(trackId, metrics.content, height, position)

template scrollArea*(key: string; position: var ScrollPosition;
                     width, height: float32; body: untyped): WidgetNode =
  block:
    var scrollUi = currentUi()
    let viewId = widgetId(key)
    scrollUi.flushReads()
    ## background before the region, on purpose: commands replay in
    ## enqueue order, so painting it after would cover the content
    scrollUi.gui.paint(viewId, fill(scrollUi.theme.panel, 0'f32))
    let entry = scrollUi.gui.enterRegion(viewId, onChange(), Hash(0), false)
    scrollUi.gui.runtime.setViewport(entry.slot, (float32(width), float32(height)))
    if entry.run:
      var content: WidgetNode
      var done = false
      try:
        content = body
        done = true
      finally:
        scrollUi.flushReads()
        if not done: scrollUi.gui.abortRegion(entry)
      scrollUi.gui.leaveRegion(entry, content)
    let view = scrollUi.gui.placeholder(entry)
    let track = ScrollTrack( key, position, float32(height))
    row([view, track], gap = px(scrollbarGap))
