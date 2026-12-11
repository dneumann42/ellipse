import ./context

type ScrollPosition* = object
  offset*: float32
  grab: float32

proc scrollbar*(ui: var WidgetUi; id: WidgetId; track: Rect;
                content, page: float32; position: var ScrollPosition;
                horizontal = false) =
  ## Update a track using this frame's pointer. Draw it with scrollbarPaint.
  let press = ui.pressIn(id, track)
  let extent = if horizontal: track.w else: track.h
  let origin = if horizontal: track.x else: track.y
  let scrollable = max(0'f32, content - page)
  position.offset = clamp(position.offset, 0'f32, scrollable)
  if scrollable == 0 or extent <= 0: return
  let thumb = min(extent, max(20'f32, extent * page / content))
  let slide = extent - thumb
  if slide <= 0: return
  if press.isSome:
    let at = (if horizontal: press.get.x else: press.get.y) - origin
    let current = slide * position.offset / scrollable
    position.grab = if at >= current and at < current + thumb: at - current else: thumb / 2
    ui.capture(id)
    ui.pointerUsed = true
    position.offset = clamp((at - position.grab) / slide, 0'f32, 1'f32) * scrollable
  else:
    let held = ui.capturing(id)
    if held.isSome:
      let at = (if horizontal: held.get.x else: held.get.y) - origin
      position.offset = clamp((at - position.grab) / slide, 0'f32, 1'f32) * scrollable

proc scrollbarPaint*(artist: Artist2D; track: Rect; content, page: float32;
                     position: ScrollPosition; theme: WidgetTheme; horizontal = false) =
  if content <= page or page <= 0: return
  let extent = if horizontal: track.w else: track.h
  let thumb = min(extent, max(20'f32, extent * page / content))
  let offset = (extent - thumb) * clamp(position.offset / (content - page), 0'f32, 1'f32)
  artist.fillRoundedRect(track, 4, theme.panel)
  let bounds = if horizontal: rect(track.x + offset, track.y, thumb, track.h)
               else: rect(track.x, track.y + offset, track.w, thumb)
  artist.fillRoundedRect(bounds, 4, theme.border)
