import std/hashes
import ./[context, scrollbar]

widget ScrollTrack(ui: var WidgetUi, key: string, position: var ScrollPosition,
                   height: float32, step = 48'f32) -> WidgetNode:
  let view = widgetId(key)
  let trackId = childId(key, "track")
  ui.gui.runtime.note(ScrollRead, view)
  let metrics = ui.gui.runtime.scrollMetrics(view)
  let wheel = ui.takeWheelOver(view)
  position.offset -= wheel.y * step
  ui.scrollbar(trackId, ui.gui.widgetBounds(trackId).get(rect(0, 0, 0, 0)),
    metrics.content, metrics.page, position)
  position.offset = clamp(position.offset, 0'f32, max(0'f32, metrics.content - metrics.page))
  ui.gui.runtime.scrollTo(view, position.offset)
  let current = position
  let theme = ui.theme
  let content = metrics.content
  let page = metrics.page
  let bar = CustomDraw(signature: hash((current.offset, content, page)),
    paint: proc(artist: Artist2D; bounds: Rect; options: DrawOptions) =
      artist.scrollbarPaint(bounds, content, page, current, theme))
  ui.gui.build:
    box(trackId, id = trackId, width = 9'px, height = px(height), shrink = 0):
      bar

template scrollArea*(ui: var WidgetUi; key: string; position: var ScrollPosition;
                     width, height: float32; body: untyped): WidgetNode =
  block:
    let viewId = widgetId(key)
    ui.flushReads()
    ## Opaque viewport background, painted BEFORE the content region
    ## is entered: segment commands replay in enqueue order, so a
    ## background enqueued after the region would cover the scrolled
    ## content with panel colour (the bounds resolve at layout time,
    ## so painting first is fine). Scrolled content must never show
    ## whatever is behind the panel through it.
    ui.gui.paint(viewId, fill(ui.theme.panel, 0'f32))
    let entry = ui.gui.enterRegion(viewId, onChange(), Hash(0), false)
    ui.gui.runtime.setViewport(entry.slot, (float32(width), float32(height)))
    if entry.run:
      var content: WidgetNode
      var done = false
      try:
        content = body
        done = true
      finally:
        ui.flushReads()
        if not done: ui.gui.abortRegion(entry)
      ui.gui.leaveRegion(entry, content)
    let view = ui.gui.placeholder(entry)
    let track = ScrollTrack(ui, key, position, float32(height))
    row([view, track], gap = 4'px)
