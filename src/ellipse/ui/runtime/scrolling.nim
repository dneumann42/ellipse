import ../[animation, drawQueue]

type
  ScrollPosition* = object
    offset*: float32 ## logical destination, in pixels
    display, lastTarget: float32
    synced: bool

  ScrollAxis* = object
    spring*: ScrollSpring
    track*, hit*: WidgetId
    content*, page*: float32
    windowed*: bool
    keeper*: WidgetId ## region that owns this axis (windowScroll caller)
    autoMeasured*: bool ## content height is layout-measured, not caller-passed

  ScrollbarGeometry* = object
    thumb*, slide*, start*: float32

const
  scrollbarWidth* = 9'f32
  scrollbarGap* = 4'f32
  scrollWheelPixels* = 48'f32

func shownOffset*(position: ScrollPosition): float32 =
  if position.synced: position.display
  else: position.offset

func requestedOffset*(position: ScrollPosition): bool =
  not position.synced or position.offset != position.lastTarget

proc syncPosition*(position: var ScrollPosition; spring: ScrollSpring) =
  position.offset = spring.target
  position.display = spring.shownOffset
  position.lastTarget = spring.target
  position.synced = true

func scrollLimit*(axis: ScrollAxis): float32 =
  max(0'f32, axis.content - axis.page)

func scrollDisplayOffset*(offset, content, page: float32): float32 =
  clamp(offset, -page, content)

proc resizeScrollAxis*(axis: var ScrollAxis; content, page: float32) =
  if axis.content == content and axis.page == page: return
  axis.content = content
  axis.page = page
  if axis.spring.anim.initialized:
    let limit = axis.scrollLimit
    axis.spring.scrollSpringLimitChanged(limit)
    if limit == 0:
      axis.spring.scrollSpringSnap(0, 0)

func scrollbarGeometry*(extent, content, page, offset: float32): ScrollbarGeometry =
  if extent <= 0 or page <= 0 or content <= page: return
  result.thumb = min(extent, max(20'f32, extent * page / content))
  result.slide = extent - result.thumb
  result.start = result.slide * clamp(offset, 0'f32, content - page) / (content - page)

func scrollbarTrack*(bounds: Rect; horizontal: bool): Rect =
  if horizontal:
    let height = min(bounds.h, scrollbarWidth)
    rect(bounds.x, bounds.y + bounds.h - height, bounds.w, height)
  else:
    let width = min(bounds.w, scrollbarWidth)
    rect(bounds.x + bounds.w - width, bounds.y, width, bounds.h)

proc paintScrollbar*(artist: Artist2D; track: Rect; content, page, offset: float32;
                     panel, thumb: Color; horizontal = false; always = false) =
  if page <= 0 or track.w <= 0 or track.h <= 0: return
  if content <= page:
    if always: artist.fillRoundedRect(track, 4, thumb)
    return
  let geom = scrollbarGeometry(if horizontal: track.w else: track.h, content, page, offset)
  artist.fillRoundedRect(track, 4, panel)
  let bounds = if horizontal: rect(track.x + geom.start, track.y, geom.thumb, track.h)
               else: rect(track.x, track.y + geom.start, track.w, geom.thumb)
  artist.fillRoundedRect(bounds, 4, thumb)
