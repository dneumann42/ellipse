import std/hashes
import ./[context, scrollbar]

widget ScrollTrack(ui: var WidgetUi, key: string, position: var ScrollPosition,
                   height: float32, step = 48'f32) -> WidgetNode:
  ## external bar for a scrollArea region. The runtime region owns the
  ## scroll spring (wheel routing + stepping, same machine as filling
  ## scrollers); this widget paints the bar from the live display
  ## offset, handles bar drags with direct tracking, and mirrors the
  ## logical offset/spring back into `position` for callers that read
  ## it (position.offset is the target, position.shownOffset the display).
  ## A non-zero position.offset before the first run is honored once as
  ## the initial placement.
  let view = widgetId(key)
  let trackId = childId(key, "track")
  ui.gui.runtime.note(ScrollRead, view)
  ui.gui.runtime.note(WheelBox, view) # wheel dirties this region same-frame
  ui.gui.runtime.setScrollStep(view, step)
  let metrics = ui.gui.runtime.scrollMetrics(view)
  let content = metrics.content
  let page = metrics.page
  let limit = max(0'f32, content - page)
  if not ui.gui.runtime.hasScrollSpring(view):
    ui.gui.runtime.scrollTo(view, clamp(position.offset, 0'f32, limit))
  let trackBounds = ui.gui.widgetBounds(trackId).get(rect(0, 0, 0, 0))
  let geom = scrollbarGeom(trackBounds, content, page, metrics.offset)
  if geom.slide > 0:
    template dragOffset(point: Vec2): float32 =
      let at = point.y - trackBounds.y
      clamp((at - position.grab) / geom.slide, 0'f32, 1'f32) * limit
    let press = ui.pressIn(trackId, trackBounds)
    if press.isSome:
      let at = press.get.y - trackBounds.y
      position.grab = if at >= geom.cur and at < geom.cur + geom.thumb:
        at - geom.cur else: geom.thumb / 2
      ui.capture(trackId, ckNsResize)
      ui.pointerUsed = true
      ui.gui.runtime.scrollTo(view, dragOffset(press.get))
    else:
      let held = ui.capturing(trackId)
      if held.isSome:
        ui.gui.runtime.scrollTo(view, dragOffset(held.get))
  if ui.gui.runtime.hasScrollSpring(view):
    position.offset = ui.gui.runtime.scrollTargetOf(view)
    position.spring = ui.gui.runtime.scrollSpringOf(view)
  position.smooth = true
  let current = position
  let theme = ui.theme
  let bar = CustomDraw(signature: hash((current.shownOffset, current.offset, content, page)),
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
    ## background before the region, on purpose: commands replay in
    ## enqueue order, so painting it after would cover the content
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
