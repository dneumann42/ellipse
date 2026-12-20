import ./context

type ScrollPosition* = object
  offset*: float32 ## logical target; clamped by scrollbar()
  grab*: float32
  spring*: ScrollSpring ## the shared scroll spring: shownOffset is display
  smooth*: bool ## animate display->offset with overscroll kicks; off = snap

func shownOffset*(p: ScrollPosition): float32 =
  if p.spring.anim.initialized: p.spring.shownOffset else: p.offset

func scrollbarGeom*(track: Rect; content, page, shown: float32;
                    horizontal = false): tuple[thumb, slide, cur: float32] =
  ## thumb size/slide range and current thumb position along the track
  let extent = if horizontal: track.w else: track.h
  let scrollable = max(0'f32, content - page)
  if extent <= 0 or content <= 0 or page <= 0 or scrollable <= 0:
    return (0'f32, 0'f32, 0'f32)
  result.thumb = min(extent, max(20'f32, extent * page / content))
  result.slide = extent - result.thumb
  result.cur = result.slide * clamp(shown, 0'f32, scrollable) / scrollable

proc scrollbar*(ui: var WidgetUi; id: WidgetId; track: Rect;
                content, page: float32; position: var ScrollPosition;
                horizontal = false) =
  ## pointer update + display step for widget-owned scrollers (the
  ## virtualized lists). Region scrollers (filling / scrollArea) are
  ## driven by the runtime spring instead; see ScrollTrack.
  ## paint separately with scrollbarPaint
  let press = ui.pressIn(id, track)
  let extent = if horizontal: track.w else: track.h
  let origin = if horizontal: track.x else: track.y
  let limit = max(0'f32, content - page)
  position.spring.scrollSpringInit(clamp(position.offset, 0'f32, limit))
  if limit == 0:
    position.offset = 0
    position.spring.scrollSpringSnap(0'f32, 0'f32)
    return
  # declare before the extent check: first build has no track bounds
  # yet, and this region may not rerun until input dirties it
  ui.noteCursor(id, if horizontal: ckEwResize else: ckNsResize)
  if extent <= 0: return
  let geom = scrollbarGeom(track, content, page, position.shownOffset, horizontal)
  if geom.slide <= 0: return
  template applyDrag(point: Vec2): untyped =
    let at = (if horizontal: point.x else: point.y) - origin
    let v = clamp((at - position.grab) / geom.slide, 0'f32, 1'f32) * limit
    position.offset = v
    position.spring.scrollSpringSnap(v, limit)
  if press.isSome:
    let at = (if horizontal: press.get.x else: press.get.y) - origin
    position.grab = if at >= geom.cur and at < geom.cur + geom.thumb:
      at - geom.cur else: geom.thumb / 2
    ui.capture(id, if horizontal: ckEwResize else: ckNsResize)
    ui.pointerUsed = true
    applyDrag(press.get)
  else:
    let held = ui.capturing(id)
    if held.isSome:
      applyDrag(held.get)
    elif position.smooth and ui.gui.animationsEnabled():
      ## caller accumulated offset (wheel) or wrote it (ensure-visible):
      ## adopt as the spring destination, excess kicks overscroll
      discard position.spring.scrollSpringRetarget(position.offset, limit)
      position.offset = position.spring.target
      if position.spring.scrollSpringStep(ui.animDt(), limit):
        ui.keepAnimating()
    else:
      position.spring.scrollSpringSnap(position.offset, limit)
      position.offset = position.spring.target

proc scrollbarPaint*(artist: Artist2D; track: Rect; content, page: float32;
                     position: ScrollPosition; theme: WidgetTheme; horizontal = false) =
  if content <= page or page <= 0: return
  let geom = scrollbarGeom(track, content, page, position.shownOffset, horizontal)
  artist.fillRoundedRect(track, 4, theme.panel)
  let bounds = if horizontal: rect(track.x + geom.cur, track.y, geom.thumb, track.h)
               else: rect(track.x, track.y + geom.cur, track.w, geom.thumb)
  artist.fillRoundedRect(bounds, 4, theme.border)

# ambient forward
proc scrollbar*(id: WidgetId; track: Rect;
                content, page: float32; position: var ScrollPosition;
                horizontal = false) =
  currentUi().scrollbar(id, track, content, page, position, horizontal)

proc stepScroll*(id, trackId: WidgetId; area, track: Rect;
                  content, page, step: float32; position: var ScrollPosition;
                  horizontal = false, wheel = true): float32 =
  ## shared step for widget-owned virtualized scrollers: accumulate
  ## wheel into the logical offset, spring-step the scrollbar (smooth,
  ## like region scrollers), clamp the target, and return the display
  ## (shown) offset to slice rows by. Callers that accumulate wheel
  ## themselves (axis folds) pass wheel = false.
  if wheel:
    let delta = takeWheel(id, area)
    if horizontal: position.offset += delta.x * step
    else: position.offset -= delta.y * step
  position.smooth = true
  scrollbar(trackId, track, content, page, position, horizontal)
  position.offset = clamp(position.offset, 0'f32, max(0'f32, content - page))
  position.shownOffset

