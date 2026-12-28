import std/hashes
import ../drawQueue
import ./[refresh, interest, scrolling]

type
  DirtyReason* = enum
    NewRegion, ParentRan, DepsChanged, TimerTick, InputEvent, Invalidated,
    Resized, Settled, Descendant

  RegionLayer* = object
    order*: int
    spec*: LayerSpec[WidgetId]

  BarState* = ref object
    offset*, content*, page*: float32
    panel*, border*: Color
    scrollAlways*: bool

  Region* = object
    id*: WidgetId
    live*: bool
    stamp*: uint32
    lifetime*: uint32
    animationWake*: int64
    parent*: int
    depth*: int
    children*: seq[int]
    visiting*: seq[int]
    visited*: int
    island*: bool
    soloFocus*: seq[FocusStop]
    parentRunning*: int
    policy*: Refresh
    deps*: Hash
    hasDeps*: bool
    dirty*: bool
    pending*: bool
    ran*: int
    running*: bool
    returnTo*: int
    savedScope*: string
    focusMark*: int
    content*: LayoutNode[WidgetId]
    placeholder*: LayoutNode[WidgetId]
    size*: WidgetSize
    memo*: LayoutMemo
    measured*: bool
    measuredAt*: int
    changedShape*: bool
    relayout*: bool
    layoutBelow*: bool
    placed*: bool
    floating*: bool
    bounds*: Rect
    boxes*: seq[tuple[id: WidgetId, bounds: Rect]]
    placedLayer*: int ## layer written by last placeBoxes (retained fast path)
    placedClip*: Option[Rect] ## clip written by last placeBoxes
    when defined(ellipseEditorPreview):
      containers*: seq[Rect]
    focus*: seq[FocusStop]
    layers*: seq[RegionLayer]
    segment*: DrawQueue
    previous*: seq[DrawPlacement]
    redraw*: bool
    recorded*: bool
    hasExtent*: bool
    extent*: Rect
    hasSubtree*: bool
    subtree*: Rect
    maxLayer*: int
    subtreeLayer*: int
    hovered*: bool
    reason*: DirtyReason
    scheduled*: int64
    inset*: tuple[left, top, right, bottom: float32]
    interests*: seq[tuple[kind: InterestKind, id: WidgetId, key: int]]
    boxContent*: bool
    anchor*: WidgetId
    widgetCounts*: seq[tuple[name: uint32, count: int]]
    forcing*: bool
    eventMark*: int
    scrolled*: bool
    viewport*: tuple[w, h: float32]
    hosted*: bool
    hostViewport*: Rect
    hostPlacement*: proc(bounds: Rect; scale: float32) {.closure.}
    hostWidth*, hostHeight*: Length
    hostGrow*, hostShrink*: float32
    hostLimits*: SizeLimits
    scrollAxes*: array[bool, ScrollAxis]
    windowOffset*: Vec2
    windowed*: bool
    scrollShown*: tuple[offset, content, page: float32]
    clipped*: bool
    clip*: Rect
    ovModeY*: OverflowMode
    filling*: bool
    barShown*: bool
    barState*: BarState

func scopeOf*(id: WidgetId): string =
  "@" & $eventIdentity(id)

func union*(a, b: Rect): Rect =
  let x0 = min(a.x, b.x)
  let y0 = min(a.y, b.y)
  rect(x0, y0, max(a.x + a.w, b.x + b.w) - x0, max(a.y + a.h, b.y + b.h) - y0)

func placeholderFor*(id: WidgetId; content: LayoutNode[WidgetId]; size: WidgetSize;
                     intrinsic: WidgetSize;
                     inset: tuple[left, top, right, bottom: float32]): LayoutNode[WidgetId] =
  let shape = content.nodeShape
  let limits = shape.limits
  if shape.isBox:
    return box(id, shape.width, shape.height, id).withSizing(shape.grow, shape.shrink, limits)
  let innerWidth = max(0'f32, size.width - inset.left - inset.right)
  let innerHeight = max(0'f32, size.height - inset.top - inset.bottom)
  let innerIntrinsicWidth = max(0'f32, intrinsic.width - inset.left - inset.right)
  let innerIntrinsicHeight = max(0'f32, intrinsic.height - inset.top - inset.bottom)
  let width = if shape.widthFraction: shape.width
              elif shape.widthSet: px(innerWidth)
              else: px(0)
  let height = if shape.heightFraction: shape.height
               elif shape.heightSet: px(innerHeight)
               else: px(0)
  let inner = box(id, px(innerIntrinsicWidth), px(innerIntrinsicHeight), id).withSizing(
    grow = 1, limits = SizeLimits(min: px(0)))
  column([inner], width = width, height = height, padding = shape.padding,
    overflowX = shape.overflowX, overflowY = shape.overflowY).withSizing(
    shape.grow, shape.shrink, limits)

func intersect*(a, b: Rect): Rect =
  let x0 = max(a.x, b.x)
  let y0 = max(a.y, b.y)
  rect(x0, y0, max(0'f32, min(a.x + a.w, b.x + b.w) - x0),
       max(0'f32, min(a.y + a.h, b.y + b.h) - y0))

func expand*(bounds: Rect; inset: tuple[left, top, right, bottom: float32]): Rect =
  rect(bounds.x - inset.left, bounds.y - inset.top,
       bounds.w + inset.left + inset.right, bounds.h + inset.top + inset.bottom)
