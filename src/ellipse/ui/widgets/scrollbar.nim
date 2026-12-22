import std/[hashes, math]
import ./[context, tooltip]

export ScrollPosition, shownOffset

proc scrollWindowOffset*(hit, track: WidgetId; content, page: float32;
                         position: var ScrollPosition; horizontal = false): float32 =
  currentUi().gui.runtime.windowScroll(hit, track, content, page, position, horizontal)
  scrollDisplayOffset(position.shownOffset, content, page)

func visibleItems*(offset, page, pitch: float32; count: int): Slice[int] =
  let first = clamp(int(floor(offset / pitch)), 0, count)
  let last = clamp(int(ceil((offset + page) / pitch)), first, count)
  first .. last - 1

proc scrollBarNode*(id: WidgetId; content, page: float32; position: ScrollPosition;
                    horizontal = false; tip = true): WidgetNode =
  let ui = currentUi()
  let theme = ui.theme
  let offset = position.shownOffset
  if tip:
    tooltip(id, if horizontal: "Scroll horizontally" else: "Scroll")
  let bar = CustomDraw(signature: hash((offset, content, page, theme.panel, theme.muted)),
    paint: proc(artist: Artist2D; bounds: Rect; options: DrawOptions) =
      artist.paintScrollbar(bounds, content, page, offset, theme.panel, theme.muted, horizontal))
  ui.gui.build:
    box(id, id = id, width = px(if horizontal: page else: scrollbarWidth),
        height = px(if horizontal: scrollbarWidth else: page), shrink = 0):
      bar

template scrollWindow*(viewId: WidgetId; width, height: float32;
                       shift: Vec2; body: untyped): WidgetNode =
  block:
    var windowUi = currentUi()
    windowUi.flushReads()
    let windowEntry = windowUi.gui.enterRegion(viewId, onChange(), Hash(0), false)
    windowUi.gui.runtime.setScrollWindow(windowEntry.slot,
      (float32(width), float32(height)), shift)
    if windowEntry.run:
      var windowContent: WidgetNode
      var windowDone = false
      try:
        windowContent = body
        windowDone = true
      finally:
        windowUi.flushReads()
        if not windowDone: windowUi.gui.abortRegion(windowEntry)
      windowUi.gui.leaveRegion(windowEntry, windowContent)
    windowUi.gui.placeholder(windowEntry)
