import std/[hashes, macros, options, strutils, tables]
import bumpy
import vmath
import ./[events, widgetIds]
import ./deps/meventgen
import ../overlays/types

export widgetIds, types

export bumpy.Rect, bumpy.rect

type
  Direction = enum
    RowDirection, ColumnDirection

  Justify* = enum
    JustifyStart, JustifyCenter, JustifyEnd, SpaceBetween, SpaceAround, SpaceEvenly

  Align* = enum
    AlignStretch, AlignStart, AlignCenter, AlignEnd

  LengthUnit = enum
    Pixels, FontPoints, ViewportFraction, ContainerFraction, Automatic

  Length* = object
    unit: LengthUnit
    amount: float32

  Insets* = object
    left*, top*, right*, bottom*: Length

  OverflowMode* = enum
    Visible, Hidden, Clip, Scroll, Auto, Inherit

  SizeLimits* = object
    ## min Automatic = CSS min-size:auto (automatic minimum size);
    ## explicit px(0) = CSS min-height:0 escape hatch
    min*: Length = Length(unit: Automatic)
    max*: Length = Length(amount: Inf)

  LayoutMetrics = object
    viewport: Rect
    fontSize: float32 = 16

  LineStyle = object
    direction: Direction
    justify: Justify
    align: Align
    padding: Insets
    gap: Length
    width, height: Length
    overflowX: OverflowMode
    overflowY: OverflowMode
    wrap: bool

  PixelStyle = object
    direction: Direction
    justify: Justify
    align: Align
    left, top, right, bottom, gap: float32
    width, height: float32
    overflowX: OverflowMode
    overflowY: OverflowMode
    wrap: bool

  LineItem = object
    basis: float32
    crossSize: float32
    crossSet: bool
    mainFraction: float32
    crossFraction: float32
    grow: float32
    shrink: float32 = 1
    minSize: float32
    maxSize: float32 = Inf

func checkSize(value: float32; name: string) =
  if not (value >= 0 and value < Inf):
    raise newException(ValueError, name & " must be finite and nonnegative")

func autoLength*(): Length =
  Length(unit: Automatic)

func isAutomatic*(length: Length): bool =
  length.unit == Automatic

func px*(amount: SomeNumber): Length =
  Length(amount: amount.float32)

func isSet*(length: Length): bool =
  ## 0 amount = auto/unset
  length.amount > 0

converter toLayoutLength*(amount: SomeNumber): Length =
  ## bare numbers mean px
  px(amount)

func pt*(amount: SomeNumber): Length =
  ## 1pt = 1 fontSize px (default 16)
  Length(unit: FontPoints, amount: amount.float32)

template `'px`*(value: static string): Length =
  const Parsed = px(parseFloat(value))
  Parsed

template `'pt`*(value: static string): Length =
  const Parsed = pt(parseFloat(value))
  Parsed

converter toInsets*(padding: Length): Insets =
  Insets(left: padding, top: padding, right: padding, bottom: padding)

converter toInsets*(padding: tuple[vertical, horizontal: Length]): Insets =
  Insets(left: padding.horizontal, top: padding.vertical,
    right: padding.horizontal, bottom: padding.vertical)

converter toInsets*(padding: tuple[top, right, bottom, left: Length]): Insets =
  Insets(left: padding.left, top: padding.top,
    right: padding.right, bottom: padding.bottom)

func fraction*(numerator, denominator: SomeInteger): Length =
  ## of viewport (root), not parent - see containerFraction
  if numerator < 0 or denominator <= 0:
    raise newException(ValueError, "viewport fractions require a nonnegative numerator and positive denominator")
  Length(unit: ViewportFraction, amount: numerator.float32 / denominator.float32)

func viewportFraction*(amount: SomeNumber): Length =
  ## 1.0 = full axis
  Length(unit: ViewportFraction, amount: amount.float32)

template `'vw`*(value: static string): Length =
  ## literal only sticks to a number token: write 0.5'vw, not (1.0/2.0)'vw
  const Parsed = viewportFraction(parseFloat(value))
  Parsed

template `'vh`*(value: static string): Length =
  const Parsed = viewportFraction(parseFloat(value))
  Parsed

func containerFraction*(amount: SomeNumber): Length =
  ## of parent content box: 1 fills parent. self-sizing parent measures
  ## against viewport first; root fraction fills root bounds
  Length(unit: ContainerFraction, amount: amount.float32)

template `'cw`*(value: static string): Length =
  const Parsed = containerFraction(parseFloat(value))
  Parsed

template `'ch`*(value: static string): Length =
  const Parsed = containerFraction(parseFloat(value))
  Parsed

func computedOverflow*(x, y: OverflowMode): tuple[x, y: OverflowMode] =
  ## CSS computed overflow: a Visible/Clip axis beside a scrollable
  ## axis computes to Auto
  result = (x, y)
  let scrollableX = x notin {OverflowMode.Visible, OverflowMode.Clip, OverflowMode.Inherit}
  let scrollableY = y notin {OverflowMode.Visible, OverflowMode.Clip, OverflowMode.Inherit}
  if scrollableY and x in {OverflowMode.Visible, OverflowMode.Clip}: result.x = OverflowMode.Auto
  if scrollableX and y in {OverflowMode.Visible, OverflowMode.Clip}: result.y = OverflowMode.Auto

func pixels(length: Length; extent, fontSize: float32): float32 =
  case length.unit
  of Pixels: length.amount
  of FontPoints: length.amount * fontSize
  of ViewportFraction: length.amount * extent
  of ContainerFraction: length.amount * extent
  of Automatic: 0

func lengthPx*(length: Length; extent, fontSize = 16'f32): float32 =
  ## resolve a length to pixels against an extent (for non-layout
  ## consumers like dock splitter sizing)
  length.pixels(extent, fontSize)

func pixelSize(width, height: Length; metrics: LayoutMetrics): tuple[width, height: float32] =
  result.width = width.pixels(metrics.viewport.w, metrics.fontSize)
  result.height = height.pixels(metrics.viewport.h, metrics.fontSize)
  result.width.checkSize("box width")
  result.height.checkSize("box height")

func checkBounds(bounds: Rect) =
  bounds.w.checkSize("bounds width")
  bounds.h.checkSize("bounds height")
  if not (abs(bounds.x) < Inf and abs(bounds.y) < Inf):
    raise newException(ValueError, "bounds origin must be finite")

func checkLimits(minimum, maximum: float32) =
  minimum.checkSize("minimum size")
  if not (maximum >= minimum):
    raise newException(ValueError, "maximum size must be at least minimum size")

func pixelStyle(style: LineStyle; metrics: LayoutMetrics): PixelStyle =
  let viewport = metrics.viewport
  let font = metrics.fontSize
  let padding = style.padding
  let extent = if style.direction == RowDirection: viewport.w else: viewport.h
  result = PixelStyle(direction: style.direction, justify: style.justify, align: style.align,
    left: padding.left.pixels(viewport.w, font), right: padding.right.pixels(viewport.w, font),
    top: padding.top.pixels(viewport.h, font), bottom: padding.bottom.pixels(viewport.h, font),
    gap: style.gap.pixels(extent, font),
    width: style.width.pixels(viewport.w, font), height: style.height.pixels(viewport.h, font),
    overflowX: style.overflowX, overflowY: style.overflowY,
    wrap: style.wrap)
  result.gap.checkSize("gap")
  result.left.checkSize("left padding")
  result.top.checkSize("top padding")
  result.right.checkSize("right padding")
  result.bottom.checkSize("bottom padding")
  result.width.checkSize("container width")
  result.height.checkSize("container height")

type FlexShare = tuple[basis, limit, weight: float64]

func distributePrecisely(shares: sink seq[FlexShare]; remaining: float64): seq[float64] =
  var remaining = remaining
  while remaining != 0:
    var totalWeight = 0.0
    for share in shares:
      totalWeight += share.weight
    let rate = if totalWeight == 0: 0.0 else: remaining / totalWeight
    var capped = false
    for share in shares.mitems:
      if share.weight == 0:
        continue
      if abs(rate * share.weight) > abs(share.limit - share.basis):
        remaining -= share.limit - share.basis
        share.basis = share.limit
        share.weight = 0
        capped = true
    if not capped:
      for share in shares.mitems:
        share.basis += rate * share.weight
      break
  for share in shares:
    result.add share.basis

proc solveLine(bounds: Rect; items: openArray[LineItem];
               style: PixelStyle): seq[Rect] =
  ## padding/gaps come off first; can't shrink enough => overflow past end.
  ## one shared flex rate (grow, or shrink*basis) with per-item caps:
  ## exact water-filling via distributePrecisely below
  checkBounds(bounds)
  if items.len == 0:
    return @[]

  let horizontal = style.direction == RowDirection
  let innerWidth = max(0.0, bounds.w.float64 - style.left - style.right)
  let innerHeight = max(0.0, bounds.h.float64 - style.top - style.bottom)
  let mainExtent = if horizontal: innerWidth else: innerHeight
  let crossExtent = if horizontal: innerHeight else: innerWidth
  let gap = style.gap.float64
  let available = mainExtent - gap * (items.len - 1).float64

  var work = newSeq[LineItem](items.len)
  for i, item in items:
    work[i] = item
    if item.mainFraction > 0:
      work[i].basis = (item.mainFraction * mainExtent).float32
    if item.crossFraction > 0:
      work[i].crossSize = (item.crossFraction * crossExtent).float32
      work[i].crossSet = true

  var baseTotal = 0.0
  for item in work:
    item.basis.checkSize("basis")
    item.crossSize.checkSize("cross size")
    baseTotal += clamp(item.basis, item.minSize, item.maxSize).float64
  let growing = available > baseTotal
  var limitTotal = 0.0
  var flex = newSeq[FlexShare](items.len)
  for i, item in work:
    let basis = clamp(item.basis, item.minSize, item.maxSize).float64
    let limit = if growing: item.maxSize.float64 else: item.minSize.float64
    let weight = if growing: item.grow.float64 else: item.shrink.float64 * item.basis.float64
    if weight > 0 and basis != limit:
      flex[i] = (basis, limit, weight)
      limitTotal += limit
    else:
      flex[i] = (basis, basis, 0.0)
      limitTotal += basis

  let target = if growing: min(available, limitTotal) else: max(available, limitTotal)
  let leftover = max(0.0, available - target)
  var leading = 0.0
  var spacing = gap
  case style.justify
  of JustifyStart: discard
  of JustifyCenter: leading = leftover / 2
  of JustifyEnd: leading = leftover
  of SpaceBetween:
    if items.len > 1:
      spacing += leftover / (items.len - 1).float64
  of SpaceAround:
    let share = leftover / items.len.float64
    leading = share / 2
    spacing += share
  of SpaceEvenly:
    leading = leftover / (items.len.float64 + 1)
    spacing += leading

  var sizes = newSeq[float64](items.len)
  if target == baseTotal or target == limitTotal:
    for i, item in flex:
      sizes[i] = if target == baseTotal: item.basis else: item.limit
  else:
    ## one shared flex rate with per-item caps is exact water-filling;
    ## distributePrecisely computes it directly (the old Kiwi solver
    ## built a fresh constraint system per container per frame)
    sizes = distributePrecisely(flex, target - baseTotal)

  let originX = bounds.x.float64 + style.left
  let originY = bounds.y.float64 + style.top
  var main = leading
  for i, item in work:
    let crossSize = if style.align == AlignStretch and not item.crossSet:
      crossExtent
    else:
      max(item.crossSize.float64, 0.0)
    let cross = case style.align
      of AlignStretch, AlignStart: 0.0
      of AlignCenter: (crossExtent - crossSize) / 2
      of AlignEnd: crossExtent - crossSize
    result.add(if horizontal:
      rect((originX + main).float32, (originY + cross).float32,
        sizes[i].float32, crossSize.float32)
    else:
      rect((originX + cross).float32, (originY + main).float32,
        crossSize.float32, sizes[i].float32))
    main += sizes[i] + spacing

type
  WidgetSize* = tuple[width, height: float32]

  LayoutNode*[Widget] = object
    grow: float32
    shrink: float32 = 1
    limits: SizeLimits
    when defined(ellipseEditorPreview):
      previewContainer: bool
    case
    of Container:
      style: LineStyle
      children: seq[LayoutNode[Widget]]
    of Box:
      id: WidgetId
      widget: Widget
      width, height: Length

  PlacedBox*[Widget] = object
    id*: WidgetId
    widget*: Widget
    bounds*: Rect

  LayoutPlacement*[Widget] = object
    boxes*: seq[PlacedBox[Widget]]
    when defined(ellipseEditorPreview):
      containers*: seq[Rect]

func isBox*[Widget](node: LayoutNode[Widget]): bool =
  case node:
  of Box: result = true
  else: discard

func isEmpty*[Widget](node: LayoutNode[Widget]): bool =
  when defined(ellipseEditorPreview):
    if node.previewContainer: return false
  case node:
  of Container(_, children): result = children.len == 0
  else: discard

when defined(ellipseEditorPreview):
  const PreviewEmptySize = 24'f32

  func markPreviewContainer*[Widget](node: sink LayoutNode[Widget]): LayoutNode[Widget] =
    result = node
    result.previewContainer = true

  func isPreviewContainer*[Widget](node: LayoutNode[Widget]): bool =
    node.previewContainer

func box*[Widget](widget: sink Widget; width = px(0);
                  height = px(0); id = WidgetId()): LayoutNode[Widget] =
  ## pass measured size when it depends on content (e.g. a button label)
  width.amount.checkSize("box width")
  height.amount.checkSize("box height")
  Box(id: id, widget: widget, width: width, height: height)

func resolveOverflow(overflow, overflowX, overflowY: OverflowMode):
    tuple[x, y: OverflowMode] =
  (x: if overflowX == OverflowMode.Inherit: overflow else: overflowX,
   y: if overflowY == OverflowMode.Inherit: overflow else: overflowY)

func row*[Widget](children: sink seq[LayoutNode[Widget]]; gap = px(0);
                  padding = Insets(); justify = JustifyStart;
                  align = AlignStretch; width = px(0);
                  height = px(0); overflow = OverflowMode.Visible;
                  overflowX = OverflowMode.Inherit; overflowY = OverflowMode.Inherit;
                  wrap = false):
    LayoutNode[Widget] =
  ## 0 width/height = size from children+gap+padding; nonzero fixes it
  width.amount.checkSize("row width")
  height.amount.checkSize("row height")
  let resolved = resolveOverflow(overflow, overflowX, overflowY)
  result = Container(children: move(children), style: LineStyle(
    direction: RowDirection, gap: gap, padding: padding, justify: justify,
    align: align, width: width, height: height,
    overflowX: resolved.x, overflowY: resolved.y, wrap: wrap))
  when defined(ellipseEditorPreview):
    result.previewContainer = true

func row*[Widget](children: openArray[LayoutNode[Widget]]; gap = px(0);
                  padding = Insets(); justify = JustifyStart;
                  align = AlignStretch; width = px(0);
                  height = px(0); overflow = OverflowMode.Visible;
                  overflowX = OverflowMode.Inherit; overflowY = OverflowMode.Inherit;
                  wrap = false):
    LayoutNode[Widget] =
  ## Array/openArray callers copy once into the sink-seq core below;
  ## seq callers bind the sink overload directly and move.
  row(@children, gap = gap, padding = padding, justify = justify,
      align = align, width = width, height = height, overflow = overflow,
      overflowX = overflowX, overflowY = overflowY, wrap = wrap)

func column*[Widget](children: sink seq[LayoutNode[Widget]]; gap = px(0);
                     padding = Insets(); justify = JustifyStart;
                     align = AlignStretch; width = px(0);
                     height = px(0); overflow = OverflowMode.Visible;
                     overflowX = OverflowMode.Inherit; overflowY = OverflowMode.Inherit;
                     wrap = false):
    LayoutNode[Widget] =
  ## 0 width/height = size from children+gap+padding; nonzero fixes it
  width.amount.checkSize("column width")
  height.amount.checkSize("column height")
  let resolved = resolveOverflow(overflow, overflowX, overflowY)
  result = Container(children: move(children), style: LineStyle(
    direction: ColumnDirection, gap: gap, padding: padding, justify: justify,
    align: align, width: width, height: height,
    overflowX: resolved.x, overflowY: resolved.y, wrap: wrap))
  when defined(ellipseEditorPreview):
    result.previewContainer = true

func column*[Widget](children: openArray[LayoutNode[Widget]]; gap = px(0);
                     padding = Insets(); justify = JustifyStart;
                     align = AlignStretch; width = px(0);
                     height = px(0); overflow = OverflowMode.Visible;
                     overflowX = OverflowMode.Inherit; overflowY = OverflowMode.Inherit;
                     wrap = false):
    LayoutNode[Widget] =
  column(@children, gap = gap, padding = padding, justify = justify,
         align = align, width = width, height = height, overflow = overflow,
         overflowX = overflowX, overflowY = overflowY, wrap = wrap)

func withSizing*[Widget](node: sink LayoutNode[Widget]; grow = 0'f32;
                         shrink = 1'f32; limits = SizeLimits()): LayoutNode[Widget] =
  ## parent main axis only; boxes and containers both
  grow.checkSize("grow")
  shrink.checkSize("shrink")
  limits.min.amount.checkSize("minimum size")
  if not (limits.max.amount >= 0):
    raise newException(ValueError, "maximum size must be nonnegative")
  if limits.min.unit == limits.max.unit:
    checkLimits(limits.min.amount, limits.max.amount)
  result = node
  result.grow = grow
  result.shrink = shrink
  result.limits = limits

func lengthOf*(unit: int; amount: float32): Length =
  ## wire codes: 0 px, 1 pt, 2 viewport fraction, 3 container fraction,
  ## 4 automatic (CSS min-size:auto; amount ignored)
  result = Length(amount: amount)
  case unit
  of 1: result.unit = FontPoints
  of 2: result.unit = ViewportFraction
  of 3: result.unit = ContainerFraction
  of 4: result.unit = Automatic
  else: discard

proc setNodeSize*[Widget](node: var LayoutNode[Widget];
                          width, height: Length) =
  ## Owl ABI hosts build node first, set sizes after: boxes direct, lines own-size
  width.amount.checkSize("node width")
  height.amount.checkSize("node height")
  case node:
  of Box(_, _, w, h):
    w = width
    h = height
  of Container(style, _):
    style.width = width
    style.height = height

proc setNodeGap*[Widget](node: var LayoutNode[Widget]; gap: Length) =
  case node:
  of Container(style, _): style.gap = gap
  else: discard

proc setNodePadding*[Widget](node: var LayoutNode[Widget]; padding: Insets) =
  case node:
  of Container(style, _): style.padding = padding
  else: discard

proc setNodeJustify*[Widget](node: var LayoutNode[Widget]; justify: Justify) =
  case node:
  of Container(style, _): style.justify = justify
  else: discard

proc setNodeAlign*[Widget](node: var LayoutNode[Widget]; align: Align) =
  case node:
  of Container(style, _): style.align = align
  else: discard

type
  FocusInput* = enum
    FocusNext, FocusPrevious, FocusActivate

  FocusEntry = tuple[id: WidgetId, tabIndex: int]

  FocusState = object
    id: WidgetId
    serial, seenSerial: uint64
    gained: WidgetId
    activated: WidgetId
    press: Option[tuple[x, y: float32]]
    current, completed: seq[FocusEntry]

type
  AttachPoint* = enum
    AttachTopLeft, AttachTop, AttachTopRight,
    AttachLeft, AttachCenter, AttachRight,
    AttachBottomLeft, AttachBottom, AttachBottomRight

  LayerSpec*[Widget] = object
    ## floated tree (popover/menu/dialog): measured standalone, point meets
    ## anchorPoint + offset. stack order: z, then order added
    key*: WidgetId  ## names layer; resolves to its hit rect
    panelId*: WidgetId  ## optional; resolves to placed panel rect
    node*: LayoutNode[Widget]
    anchor*: WidgetId  ## lower-layer widget; empty = viewport
    point*: AttachPoint
    anchorPoint*: AttachPoint
    offsetX*, offsetY*: float32
    z*: int
    fill*: bool
    modal*: bool  ## hit = whole viewport; focus/pointer stay out of layers below
    fitViewport*: bool = true  ## flip, then shift, to stay in viewport
    passThrough*: bool  ## pointer falls through (toast)
    presentation*: OverlayPresentation
    nativeTitle*: string

  LayerInfo = object
    key, panelId: WidgetId
    panel, hit: Rect
    modal: bool
    surface: WidgetId

  ExternalLayer* = object
    key*: WidgetId
    panel*: Rect
    presentation*: OverlayPresentation
    nativeTitle*: string
    modal*, passThrough*: bool
    parentPosition*: Vec2
    surface*: WidgetId  ## external surface this layer is anchored in; empty = main window

  LineBreak = tuple[start, count: int, cross: float32]

  MeasuredLayout = ref object
    width, height: float32
    intrinsicWidth, intrinsicHeight: float32
    case
    of Leaf:
      discard
    of Branch:
      style: PixelStyle
      items: seq[LineItem]
      children: seq[MeasuredLayout]
      solvedBounds: Option[Rect]
      rectangles: seq[Rect]
      lines: seq[LineBreak]

  LayoutState* = object
    measured: MeasuredLayout
    frameResolved: bool
    events: EventState
    focus: FocusState
    callCounts: Table[uint, int] ## keyed by interned site-key pointer
    metrics: LayoutMetrics
    preferred: Table[WidgetId, tuple[width, height: Length]]
    resolved: Table[WidgetId, Rect]
    layers: seq[LayerInfo]
    externalLayers*: seq[ExternalLayer]
    layerOf: Table[WidgetId, int]
    clips: Table[WidgetId, Rect]
    idScope: string
    layerBoxes: seq[WidgetId]
    keyboardSurface: WidgetId
    surfaceFocus: Table[WidgetId, WidgetId]

var activeLayout {.threadvar.}: ptr LayoutState

proc activateLayout*(state: var LayoutState):
    tuple[layout: ptr LayoutState; events: ptr EventState] =
  ## manual gui.build context for hosts calling widgets between frames; pair w/ deactivateLayout
  result.layout = activeLayout
  result.events = pushActiveEventState(addr state.events)
  activeLayout = addr state

proc deactivateLayout*(
    previous: tuple[layout: ptr LayoutState; events: ptr EventState]) =
  activeLayout = previous.layout
  popActiveEventState(previous.events)

func occluded*(state: LayoutState; id: WidgetId; x, y: float32): bool
func surfaceOf*(state: LayoutState; id: WidgetId): WidgetId

include ./deps/focus

proc eventLog*(state: LayoutState): seq[EventRecord] =
  state.events.eventLog()

proc currentEventLog*(state: LayoutState): seq[EventRecord] =
  state.events.currentEventLog()

proc widgetTrace*(state: LayoutState): seq[WidgetTrace] =
  state.events.widgetTrace()

func itemOverflow[Widget](node: LayoutNode[Widget]; horizontal: bool):
    OverflowMode =
  case node:
  of Box: result = Visible
  of Container(style, _):
    let computed = computedOverflow(style.overflowX, style.overflowY)
    result = if horizontal: computed.x else: computed.y

func isBox(m: MeasuredLayout): bool =
  case m:
  of Leaf: result = true
  else: discard

func measure[Widget](node: LayoutNode[Widget]; previous: MeasuredLayout;
                     metrics: LayoutMetrics):
    MeasuredLayout =
  case node:
  of Box(_, _, widthLen, heightLen):
    var (width, height) = pixelSize(widthLen, heightLen, metrics)
    when defined(ellipseEditorPreview):
      if node.previewContainer:
        if width == 0: width = PreviewEmptySize
        if height == 0: height = PreviewEmptySize
    if previous != nil and previous.isBox and
        previous.width == width and previous.height == height:
      return previous
    ## a fraction length is a definite size, not content: its
    ## automatic minimum is 0, like CSS min-content of an empty box
    return Leaf(width: width, height: height,
      intrinsicWidth: if widthLen.unit in {ContainerFraction,
        ViewportFraction}: 0 else: width,
      intrinsicHeight: if heightLen.unit in {ContainerFraction,
        ViewportFraction}: 0 else: height)
  of Container(nodeStyle, childNodes):
    let style = pixelStyle(nodeStyle, metrics)
    var wasContainer = false
    var prevStyle: PixelStyle
    var prevItems: seq[LineItem]
    var prevChildren: seq[MeasuredLayout]
    var prevSolved: Option[Rect]
    var prevRectangles: seq[Rect]
    if previous != nil:
      case previous:
      of Branch(style, items, children, solved, rects, _):
        wasContainer = true
        prevStyle = style
        prevItems = items
        prevChildren = children
        prevSolved = solved
        prevRectangles = rects
      else:
        discard
    let horizontal = style.direction == RowDirection
    let extent = if horizontal: metrics.viewport.w else: metrics.viewport.h
    var measuredChildren: seq[MeasuredLayout]
    var items: seq[LineItem]
    var unchanged = wasContainer and prevStyle == style and
      prevChildren.len == childNodes.len
    for i in 0 ..< childNodes.len:
      let child {.cursor.} = childNodes[i]
      let prior = if wasContainer and i < prevChildren.len:
                    prevChildren[i]
                  else: nil
      let measured = measure(child, prior, metrics)
      let basis = if horizontal: measured.width else: measured.height
      let crossSize = if horizontal: measured.height else: measured.width
      var childWidth, childHeight: Length
      case child:
      of Box(_, _, w, h):
        childWidth = w
        childHeight = h
      of Container(style, _):
        childWidth = style.width
        childHeight = style.height
      let mainLength = if horizontal: childWidth else: childHeight
      let crossLength = if horizontal: childHeight else: childWidth
      let crossSet = not child.isBox and
        (crossLength.unit != Pixels or crossLength.amount > 0)
      let mainFraction = if mainLength.unit == ContainerFraction: mainLength.amount
                         else: 0
      let crossFraction = if crossLength.unit == ContainerFraction: crossLength.amount
                          else: 0
      let maximum = child.limits.max.pixels(extent, metrics.fontSize)
      let minimum =
        if child.limits.min.unit == Automatic:
          ## CSS automatic minimum size: content size, but 0 when the
          ## item's computed overflow on this axis is not Visible (a
          ## scroll/clip container may shrink below its content)
          if itemOverflow(child, horizontal) != OverflowMode.Visible: 0'f32
          else: min(if horizontal: measured.intrinsicWidth
                    else: measured.intrinsicHeight, maximum)
        else:
          child.limits.min.pixels(extent, metrics.fontSize)
      checkLimits(minimum, maximum)
      let item = LineItem(basis: basis, crossSize: crossSize, crossSet: crossSet,
        mainFraction: mainFraction, crossFraction: crossFraction,
        grow: child.grow, shrink: child.shrink, minSize: minimum, maxSize: maximum)
      if unchanged:
        if measured == prior and item == prevItems[i]:
          continue
        unchanged = false
        measuredChildren = prevChildren[0 ..< i]
        items = prevItems[0 ..< i]
      measuredChildren.add measured
      items.add item
    if unchanged:
      return previous
    let definiteMain = if horizontal: style.width else: style.height
    var lines: seq[LineBreak]
    if items.len > 0:
      if style.wrap and definiteMain > 0:
        var lineStart = 0
        var lineMain = 0'f32
        var lineCross = 0'f32
        for i, item in items:
          let itemMain = clamp(item.basis, item.minSize, item.maxSize)
          let needed = if i == lineStart: itemMain
                       else: lineMain + style.gap + itemMain
          if i > lineStart and needed > definiteMain:
            lines.add (start: lineStart, count: i - lineStart, cross: lineCross)
            lineStart = i
            lineMain = itemMain
            lineCross = item.crossSize
          else:
            lineMain = needed
            lineCross = max(lineCross, item.crossSize)
        lines.add (start: lineStart, count: items.len - lineStart,
                   cross: lineCross)
      else:
        var cross = 0'f32
        for item in items:
          cross = max(cross, item.crossSize)
        lines.add (start: 0, count: items.len, cross: cross)
    var main = 0'f32
    var cross = 0'f32
    for line in lines:
      var lineMain = style.gap * max(0, line.count - 1).float32
      for i in line.start ..< line.start + line.count:
        lineMain += clamp(items[i].basis, items[i].minSize, items[i].maxSize)
      main = max(main, lineMain)
      cross += line.cross
    if lines.len > 1:
      cross += style.gap * (lines.len - 1).float32
    var intrinsicWidth = (if horizontal: main else: cross) + style.left + style.right
    var intrinsicHeight = (if horizontal: cross else: main) + style.top + style.bottom
    when defined(ellipseEditorPreview):
      if node.previewContainer and childNodes.len == 0:
        intrinsicWidth = max(intrinsicWidth, PreviewEmptySize)
        intrinsicHeight = max(intrinsicHeight, PreviewEmptySize)
    let carrySolved = wasContainer and prevStyle == style and prevItems == items
    result = Branch(style: style, items: items, children: measuredChildren,
      solvedBounds: (if carrySolved: prevSolved else: none(Rect)),
      rectangles: (if carrySolved: prevRectangles else: @[]),
      lines: lines,
      width: intrinsicWidth, height: intrinsicHeight,
      intrinsicWidth: intrinsicWidth, intrinsicHeight: intrinsicHeight)
    if style.width > 0:
      result.width = style.width + style.left + style.right
    if style.height > 0:
      result.height = style.height + style.top + style.bottom

proc place[Widget](node: LayoutNode[Widget]; measured: MeasuredLayout;
                   bounds: Rect; placement: var LayoutPlacement[Widget]) =
  when defined(ellipseEditorPreview):
    if node.previewContainer:
      placement.containers.add bounds
  case node:
  of Box(id, widget, _, _):
    placement.boxes.add PlacedBox[Widget](id: id, widget: widget, bounds: bounds)
  of Container(_, children):
    case measured:
    of Branch(style, items, measuredChildren, solvedBounds, rectangles, lines):
      if solvedBounds != some(bounds):
        if lines.len <= 1:
          rectangles = solveLine(bounds, items, style)
        else:
          rectangles = newSeq[Rect](items.len)
          var crossOffset = 0'f32
          for line in lines:
            let lineBounds = if style.direction == RowDirection:
              rect(bounds.x, bounds.y + crossOffset, bounds.w,
                   line.cross + style.top + style.bottom)
            else:
              rect(bounds.x + crossOffset, bounds.y,
                   line.cross + style.left + style.right, bounds.h)
            let lineRects = solveLine(lineBounds,
              items[line.start ..< line.start + line.count], style)
            for j, r in lineRects:
              rectangles[line.start + j] = r
            crossOffset += line.cross + style.gap
        solvedBounds = some(bounds)
      for i, rectangle in rectangles:
        place(children[i], measuredChildren[i], rectangle, placement)
    else:
      discard

func rootBounds[Widget](node: LayoutNode[Widget]; measured: MeasuredLayout;
                        bounds: Rect): Rect =
  case node:
  of Box:
    result = bounds
  of Container(style, _):
    result = bounds
    if style.width.unit != ContainerFraction and style.width.amount > 0:
      result.w = measured.width
    if style.height.unit != ContainerFraction and style.height.amount > 0:
      result.h = measured.height

proc beginFrame*(state: var LayoutState) =
  ## prev resolved bounds stay valid til next successful resolve
  state.events.beginEventFrame()
  state.focus.beginFocusFrame()
  state.frameResolved = false
  state.callCounts.clear()
  state.preferred.clear()

proc beginFrame*(state: var LayoutState; viewport: Rect; fontSize = 16'f32) =
  checkBounds(viewport)
  fontSize.checkSize("font size")
  state.beginFrame()
  state.metrics = LayoutMetrics(viewport: viewport, fontSize: fontSize)

proc declareBox[Widget](state: var LayoutState; widget: sink Widget;
                        width, height: Length; id: WidgetId;
                        site: string): LayoutNode[Widget] {.used.} =
  var identity = id
  let generateId = identity == WidgetId()
  let site = if state.idScope.len == 0: site else: state.idScope & "|" & site
  var siteKey: uint
  var occurrence = 0
  if generateId:
    let e = internedIdKey(site)
    siteKey = cast[uint](e.key)
    occurrence = state.callCounts.getOrDefault(siteKey)
    identity = automaticWidgetIdInterned(e, occurrence)
  if state.preferred.hasKey(identity):
    raise newException(ValueError, "duplicate widget ID: " & identity.widgetIdLabel)
  result = box(widget, width, height, identity)
  state.preferred[identity] = (width, height)
  state.events.noteBoxDeclaration()
  if generateId:
    state.callCounts[siteKey] = occurrence + 1

template box*[Widget](state: var LayoutState; widget: Widget;
                      width = px(0); height = px(0);
                      id = WidgetId()): LayoutNode[Widget] =
  ## auto id = call site + occurrence; use explicit id if items reorder at same site
  const SiteInfo = instantiationInfo(fullPaths = true)
  const SiteText = SiteInfo.filename & ":" & $SiteInfo.line & ":" &
    $SiteInfo.column
  state.declareBox(widget, width, height, id, SiteText)

proc expandPaint(body, painter, widget: NimNode): NimNode =
  result = newStmtList()
  for statement in body:
    case statement.kind
    of nnkForStmt, nnkWhileStmt:
      let loop = statement.copyNimTree()
      loop[^1] = expandPaint(statement[^1], painter, widget)
      result.add loop
    of nnkIfStmt, nnkWhenStmt:
      let conditional = statement.copyNimTree()
      for i, branch in statement:
        conditional[i][^1] = expandPaint(branch[^1], painter, widget)
      result.add conditional
    of nnkLetSection, nnkVarSection, nnkConstSection, nnkCommentStmt, nnkDiscardStmt:
      result.add statement
    else:
      let paint = newCall(newDotExpr(painter, ident("paint")), widget, statement)
      paint.copyLineInfo(statement)
      result.add paint

proc isLayoutEventSection(node: NimNode): bool =
  node.kind == nnkCommand and node.len > 0 and
    node[0].kind in {nnkIdent, nnkSym} and
    (node[0].eqIdent("event") or node[0].eqIdent("emits"))

proc assignmentTarget(node: NimNode): string =
  if node.kind == nnkAsgn and node[0].kind in {nnkIdent, nnkSym}:
    node[0].strVal
  else:
    ""

proc requireSingleRoot(body: NimNode): NimNode =
  ## the one root child of a `ui`/`gui.build` block, or a named error:
  ## empty block, or more than one top-level child (wrap in a container)
  if body.kind != nnkStmtList:
    error("`ui`/`gui.build` requires an indented block holding exactly " &
      "one root layout expression", body)
  var children: seq[NimNode] = @[]
  for stmt in body:
    if stmt.kind != nnkCommentStmt:
      children.add stmt
  if children.len == 0:
    error("`ui`/`gui.build` block is empty: add exactly one root layout " &
      "expression, e.g.:\n  ui.build:\n    column:\n      ...", body)
  if children.len > 1:
    var lines = ""
    for i, child in children:
      if i > 0: lines.add ", "
      lines.add "line " & $child.lineInfoObj.line
    error("`ui`/`gui.build` takes exactly one root node, found " &
      $children.len & " top-level expressions (" & lines & "). " &
      "Wrap them in a container, or build extras into vars above the " &
      "build, e.g.:\n  ui.build:\n    column:\n      " &
      "FirstWidget(...)\n      SecondWidget(...)\n" &
      "or build a `seq` for dynamic children and pass it explicitly " &
      "(`row(children)`)", children[1])
  result = children[0]
  if not yieldsLayoutValue(result):
    error("`ui` requires a single root layout expression, not " &
      layoutStatementDescription(result) &
      ". End the block with a bare layout call or node variable; move " &
      "assignments and other statements above the `ui` call, or build " &
      "the node into a `var` under a statement-level `handleEvents` first.",
      result)


proc expandUi(node, state: NimNode; painter = newEmptyNode()): NimNode

proc isLayoutInsert(node: NimNode): bool =
  ## `insert expr[, expr...]` inside a row/column block
  node.kind in {nnkCall, nnkCommand} and node.len > 1 and
    node[0].kind in {nnkIdent, nnkSym} and node[0].eqIdent("insert")

proc isLayoutEmit(node: NimNode): bool =
  node.kind in {nnkCall, nnkCommand} and node.len > 0 and
    node[0].kind in {nnkIdent, nnkSym} and node[0].eqIdent("emit")

proc layoutBlockDynamic(node: NimNode): bool =
  ## statements a static bracket cannot express: loops, conditionals,
  ## case, declarations/assignments, `insert expr`
  case node.kind
  of nnkCommentStmt: false
  of nnkForStmt, nnkWhileStmt, nnkCaseStmt, nnkStmtList, nnkDiscardStmt,
      nnkLetSection, nnkVarSection, nnkConstSection, nnkAsgn: true
  of nnkIfStmt, nnkWhenStmt: not yieldsLayoutValue(node)
  else: isLayoutInsert(node)

proc layoutBlockStmts(node: NimNode): seq[NimNode] =
  if node.kind == nnkStmtList:
    for stmt in node: result.add stmt
  else:
    result.add node

proc expandLayoutBlockStmt(stmt, children, state: NimNode;
                           painter = newEmptyNode()): NimNode =
  ## one row/column-block statement -> statements that add layout
  ## values to `children` (loops/ifs recurse, decls/assigns pass)
  result = newStmtList()
  template addChild(expr: NimNode) =
    result.add newCall(newDotExpr(children, ident("add")), expr)
  case stmt.kind
  of nnkCommentStmt:
    discard
  of nnkForStmt, nnkWhileStmt:
    let loop = stmt.copyNimTree()
    loop[^1] = newStmtList()
    for s in layoutBlockStmts(stmt[^1]):
      loop[^1].add expandLayoutBlockStmt(s, children, state, painter)
    result.add loop
  of nnkIfStmt, nnkWhenStmt, nnkCaseStmt:
    let branchy = stmt.copyNimTree()
    for i in 0 ..< stmt.len:
      if stmt.kind == nnkCaseStmt and i == 0: continue
      branchy[i][^1] = newStmtList()
      for s in layoutBlockStmts(stmt[i][^1]):
        branchy[i][^1].add expandLayoutBlockStmt(s, children, state, painter)
    result.add branchy
  of nnkStmtList:
    for s in stmt:
      result.add expandLayoutBlockStmt(s, children, state, painter)
  of nnkLetSection, nnkVarSection, nnkConstSection:
    let decl = stmt.copyNimTree()
    for def in decl:
      if def.kind == nnkIdentDefs and def.len > 0 and
          def[^1].kind != nnkEmpty:
        def[^1] = expandUi(def[^1], state, painter)
    result.add decl
  of nnkAsgn:
    let assign = stmt.copyNimTree()
    assign[1] = expandUi(assign[1], state, painter)
    result.add assign
  of nnkBreakStmt, nnkContinueStmt:
    result.add stmt.copyNimTree()
  of nnkDiscardStmt:
    let disc = stmt.copyNimTree()
    if disc.len > 0:
      disc[0] = expandUi(disc[0], state, painter)
    result.add disc
  else:
    if isLayoutEmit(stmt):
      result.add stmt.copyNimTree()
    elif isLayoutInsert(stmt):
      for i in 1 ..< stmt.len:
        addChild(expandUi(stmt[i], state, painter))
    elif yieldsLayoutValue(stmt):
      addChild(expandUi(stmt, state, painter))
    else:
      error("`" & layoutStatementDescription(stmt) &
        "` cannot appear in a layout block: use a bare layout " &
        "expression, `insert expr`, a `for` loop or an `if` to add " &
        "children; declarations and assignments run as statements. " &
        "Anything else belongs above the `ui`/`gui.build` call " &
        "(build the node into a `var` first).", stmt)
proc expandUi(node, state: NimNode; painter = newEmptyNode()): NimNode =
  if node.kind notin {nnkCall, nnkCommand} or
      node[0].kind notin {nnkIdent, nnkSym}:
    return node

  let isContainer = node[0].eqIdent("row") or node[0].eqIdent("column") or
    node[0].eqIdent("Row") or node[0].eqIdent("Column")
  let isBox = node[0].eqIdent("box")
  let hasChildren = node.len > 1 and node[^1].kind == nnkStmtList
  if hasChildren and node[0].eqIdent("handleEvents"):
    # handleEvents in ui tree is expression position, so block must yield a
    # node: last non-event stmt is the value. stmt-position handleEvents
    # (result = ... in widget body) never reaches expandUi.
    let sourceBody = node[^1]
    var lastIndex = -1
    for i, stmt in sourceBody:
      if not isLayoutEventSection(stmt):
        lastIndex = i
    if lastIndex < 0:
      error("`handleEvents` inside `ui`/`gui.build` is a layout expression, " &
        "but this block holds only `event`/`emits` sections and no layout " &
        "expression to return. End the block with the layout node, e.g.:\n" &
        "  handleEvents:\n    event Changed(e): ...\n    MyWidget(...)\n" &
        "Or move `handleEvents` into statement position outside the build " &
        "when it only performs side effects.", node)
    let last = sourceBody[lastIndex]
    if not yieldsLayoutValue(last):
      let target = assignmentTarget(last)
      if target == "result":
        error("`handleEvents` inside `ui`/`gui.build` is a layout expression, " &
          "so it must end with a bare layout expression, not `result = ...`. " &
          "The assignment sets the enclosing proc's result and leaves the " &
          "`handleEvents` block with no value -- previously reported only as " &
          "the generated block 'has no type'. Drop `result =` so the call " &
          "becomes the child/root value, e.g.:\n" &
          "  handleEvents:\n    event MenuPicked(e): picked = e.label\n" &
          "    MenuTree( \"file\", \"File\"):\n      ...\n" &
          "If statements must run after the handler fires, use statement " &
          "position instead: build the node into a `var` under `handleEvents` " &
          "outside the build, react to the handler's results, then pass " &
          "that var to the layout.", last)
      elif last.kind == nnkAsgn:
        error("`handleEvents` inside `ui`/`gui.build` is a layout expression, " &
          "so its last non-event statement must be a bare layout expression, " &
          "not an assignment" &
          (if target.len > 0: " to `" & target & "`" else: "") &
          ". The block's value is its last statement, and an assignment has " &
          "none. End the block with the bare call or the variable itself, or " &
          "move the assignment above the `ui.build` call: declare the node `var`, assign " &
          "it under a statement-level `handleEvents`, then use the var here.",
          last)
      else:
        error("`handleEvents` inside `ui`/`gui.build` is a layout expression, " &
          "so its last non-event statement must be a layout expression, not " &
          layoutStatementDescription(last) &
          ". End the block with e.g. `MenuTree(...)`, `box(...)` or a node " &
          "variable; move other statements above the `ui`/`gui.build` call.",
          last)
    result = node.copyNimTree()
    result[^1][lastIndex] = expandUi(result[^1][lastIndex], state, painter)
    return
  if not isContainer and not isBox:
    # other calls: expand inside args/block so container widgets can hold children; skip event blocks
    var hasEventBlock = false
    if hasChildren:
      for stmt in node[^1]:
        if stmt.kind == nnkCommand and stmt.len > 0 and
            stmt[0].kind == nnkIdent and
            (stmt[0].strVal == "event" or stmt[0].strVal == "emits"):
          hasEventBlock = true
    if not hasEventBlock:
      result = node.copyNimTree()
      for i in 1 ..< result.len - ord(hasChildren):
        let argument = result[i]
        if argument.kind == nnkBracket:
          for j, element in argument:
            argument[j] = expandUi(element, state, painter)
      if hasChildren:
        for i, child in result[^1]:
          result[^1][i] = expandUi(child, state, painter)
      return
    return node
  if hasChildren and isBox and painter.kind == nnkEmpty:
    error("drawing blocks on boxes require gui.build", node[^1])

  result = newCall(node[0])
  result.copyLineInfo(node)
  var dynamicBody = newEmptyNode()
  var dynamicChildren: NimNode
  if hasChildren and isContainer:
    var dynamic = false
    for child in node[^1]:
      if layoutBlockDynamic(child):
        dynamic = true
        break
    if dynamic:
      ## loops/conditionals/inserts: collect into a generated seq at
      ## statement level, then call row/column with it
      dynamicChildren = genSym(nskVar, "layoutChildren")
      dynamicBody = newStmtList()
      for child in node[^1]:
        dynamicBody.add expandLayoutBlockStmt(child, dynamicChildren,
          state, painter)
      result.add dynamicChildren
    else:
      let children = newNimNode(nnkBracket, node[^1])
      for child in node[^1]:
        if child.kind == nnkCommentStmt:
          continue
        if not yieldsLayoutValue(child):
          error("`" & node[0].strVal &
            "` block holds one layout expression per line, not " &
            layoutStatementDescription(child) &
            ". Use a bare layout expression or `insert expr` per " &
            "child, `for` loops and `if`s for dynamic children; " &
            "anything else belongs above the `ui`/`gui.build` call.", child)
        children.add expandUi(child, state, painter)
      let seqChildren = newNimNode(nnkPrefix, node[^1])
      seqChildren.add newIdentNode("@")
      seqChildren.add children
      result.add seqChildren  elif isBox and state.kind != nnkEmpty:
    result.add state

  let sizing = newCall(bindSym"withSizing")
  for i in 1 ..< node.len - ord(hasChildren):
    var argument = node[i]
    if argument.kind == nnkBracket:
      let expanded = argument.copyNimTree()
      for j, element in expanded:
        expanded[j] = expandUi(element, state, painter)
      let seqArgument = newNimNode(nnkPrefix, expanded)
      seqArgument.add newIdentNode("@")
      seqArgument.add expanded
      argument = seqArgument
    if argument.kind == nnkExprEqExpr and
        (argument[0].eqIdent("grow") or argument[0].eqIdent("shrink") or
         argument[0].eqIdent("limits")):
      sizing.add argument
    else:
      result.add argument
  if sizing.len > 1:
    sizing.insert(1, result)
    result = sizing
  if dynamicBody.kind != nnkEmpty:
    ## seq element type from the first static child (typeof needs no
    ## evaluation); all-dynamic blocks fall back to WidgetNode
    var seqType = newTree(nnkBracketExpr, ident("seq"),
      ident("WidgetNode"))
    for child in node[^1]:
      if child.kind == nnkCommentStmt or layoutBlockDynamic(child) or
          child.kind in {nnkIfStmt, nnkWhenStmt, nnkCaseStmt, nnkForStmt,
            nnkWhileStmt, nnkStmtList}:
        continue
      let expr = expandUi(if isLayoutInsert(child): child[1] else: child,
        state, painter)
      seqType = newTree(nnkBracketExpr, ident("seq"),
        newCall(ident("typeof"), expr))
      break
    let callExpr = result
    result = quote do:
      block:
        var `dynamicChildren`: `seqType`
        `dynamicBody`
        `callExpr`
  if hasChildren and isBox:
    let widget = genSym(nskLet, "widget")
    let commands = expandPaint(node[^1], painter, widget)
    let box = result
    result = quote do:
      block:
        let `widget` = `box`
        `commands`
        `widget`

macro ui*(body: untyped): untyped =
  runnableExamples:
    let page = ui:
      column(gap = 8'px):
        box("Toolbar", height = 2'pt)
        row(gap = 8'px, grow = 1):
          box("Sidebar", width = fraction(1, 3))
          box("Content", grow = 1)
    doAssert page.layout(rect(0, 0, 300, 160))[2].bounds == rect(108, 40, 192, 120)
    let panel = ui:
      column(width = fraction(1, 2), height = 200'px):
        box("Menu", height = 40'px)
    doAssert panel.layout(rect(0, 0, 300, 160))[0].bounds == rect(0, 0, 150, 40)

  expandUi(requireSingleRoot(body), newEmptyNode())

proc expandStateUi(state, body, painter: NimNode): NimNode =
  let root = requireSingleRoot(body)
  let frame = genSym(nskLet, "frame")
  let tree = expandUi(root, newTree(nnkBracketExpr, frame), painter)
  result = quote do:
    block:
      let `frame`: ptr LayoutState = addr `state`
      let previous = activeLayout
      activeLayout = `frame`
      try:
        withEventState(`frame`[].events):
          `tree`
      finally:
        activeLayout = previous

macro ui*(state, body: untyped): untyped =
  expandStateUi(state, body, newEmptyNode())

macro ui*(state, painter, body: untyped): untyped =
  expandStateUi(state, body, painter)

func id*[Widget](node: LayoutNode[Widget]): WidgetId =
  case node:
  of Box(id, _, _, _):
    result = id
  else:
    raise newException(ValueError, "only boxes have widget IDs")

func layoutResolved*(state: LayoutState): bool =
  state.frameResolved

func widgetBounds*(state: LayoutState; id: WidgetId): Option[Rect] =
  state.resolved.withValue(id, bounds):
    return some(bounds)

func preferredSize*[Widget](node: LayoutNode[Widget]; viewport = Rect();
                            fontSize = 16'f32): WidgetSize =
  ## supply viewport if using fractional lengths
  case node:
  of Box(_, _, width, height):
    checkBounds(viewport)
    fontSize.checkSize("font size")
    result = pixelSize(width, height,
      LayoutMetrics(viewport: viewport, fontSize: fontSize))
  else:
    raise newException(ValueError, "only boxes have a preferred widget size")

func contentSize*[Widget](node: LayoutNode[Widget]; viewport: Rect;
                          fontSize = 16'f32): WidgetSize =
  checkBounds(viewport)
  fontSize.checkSize("font size")
  let measured = measure(node, nil, LayoutMetrics(viewport: viewport, fontSize: fontSize))
  (width: measured.width, height: measured.height)

func widgetSize*(state: LayoutState; id: WidgetId): Option[WidgetSize] =
  ## last resolved size, else preferred pre-resolve; final flex size only after resolve
  let bounds = state.widgetBounds(id)
  if bounds.isSome:
    let rect = bounds.get
    return some((width: rect.w, height: rect.h))
  if state.preferred.hasKey(id):
    let preferred = state.preferred[id]
    return some(pixelSize(preferred.width, preferred.height, state.metrics))

func attachFraction(point: AttachPoint): tuple[x, y: float32] =
  let column = ord(point) mod 3
  let row = ord(point) div 3
  (column.float32 / 2, row.float32 / 2)

func flip(point: AttachPoint; horizontal: bool): AttachPoint =
  let column = ord(point) mod 3
  let row = ord(point) div 3
  if horizontal: AttachPoint(row * 3 + 2 - column)
  else: AttachPoint((2 - row) * 3 + column)

func layerRect(spec: LayerSpec; anchor, viewport: Rect;
               width, height: float32): Rect =
  let w = min(width, viewport.w)
  let h = min(height, viewport.h)
  proc at(point, anchorPoint: AttachPoint; dx, dy: float32): Rect =
    let a = anchorPoint.attachFraction
    let p = point.attachFraction
    rect(anchor.x + anchor.w * a.x - w * p.x + dx,
         anchor.y + anchor.h * a.y - h * p.y + dy, w, h)
  result = at(spec.point, spec.anchorPoint, spec.offsetX, spec.offsetY)
  if not spec.fitViewport:
    return
  let right = viewport.x + viewport.w
  let bottom = viewport.y + viewport.h
  if result.x + w > right or result.x < viewport.x:
    let flipped = at(spec.point.flip(true), spec.anchorPoint.flip(true),
                     -spec.offsetX, spec.offsetY)
    if flipped.x >= viewport.x and flipped.x + w <= right:
      result.x = flipped.x
  if result.y + h > bottom or result.y < viewport.y:
    let flipped = at(spec.point.flip(false), spec.anchorPoint.flip(false),
                     spec.offsetX, -spec.offsetY)
    if flipped.y >= viewport.y and flipped.y + h <= bottom:
      result.y = flipped.y
  result.x = clamp(result.x, viewport.x, right - w)
  result.y = clamp(result.y, viewport.y, bottom - h)

proc placeLayers[Widget](state: var LayoutState; specs: openArray[LayerSpec[Widget]];
                         viewport: Rect; metrics: LayoutMetrics;
                         placed: var OrderedTable[WidgetId, PlacedBox[Widget]]) =
  var prevSurface = newSeq[WidgetId](specs.len)
  for i, spec in specs:
    if spec.anchor != WidgetId():
      prevSurface[i] = state.surfaceOf(spec.anchor)
  state.layers.setLen(0)
  state.externalLayers.setLen(0)
  state.layerOf.clear()
  var order = newSeq[int](specs.len)
  for i in 0 ..< specs.len: order[i] = i
  for i in 1 ..< order.len:
    var j = i
    while j > 0 and specs[order[j - 1]].z > specs[order[j]].z:
      swap(order[j - 1], order[j])
      dec j
  # A layer anchored in an external surface must be placed after that
  # surface's layer, whatever the z values: its panel-local anchor offset
  # (and the renderer's surface-origin lookup) depend on the surface
  # being placed first. prevSurface is last frame's surfaceOf(anchor).
  for _ in 0 ..< order.len:
    var moved = false
    for pos in 0 ..< order.len:
      let idx = order[pos]
      let surf = prevSurface[idx]
      if surf == WidgetId(): continue
      var surfPos = -1
      for j, other in order:
        if specs[other].key == surf:
          surfPos = j
          break
      if surfPos > pos:
        order.delete(pos)
        order.insert(idx, surfPos)
        moved = true
        break
    if not moved: break
  for index in order:
    let spec = specs[index]
    var area = viewport
    var anchor = area
    var surface = WidgetId()
    var measureMetrics = metrics
    if spec.presentation.external:
      # Disjoint layout spaces keep parent input and paint from reaching
      # child widgets. The native position is tracked separately.
      area = rect(-8192'f32 * float32(state.externalLayers.len + 1), 0, 8192, 8192)
      anchor = rect(area.x, area.y, 0, 0)
      surface = spec.key
      if spec.presentation.fullscreen and spec.presentation.fullW > 0:
        measureMetrics.viewport = rect(0, 0, spec.presentation.fullW,
          spec.presentation.fullH)
    elif spec.anchor != WidgetId():
      if not state.resolved.hasKey(spec.anchor):
        continue
      anchor = state.resolved[spec.anchor]
      surface = state.surfaceOf(spec.anchor)
      if surface == WidgetId():
        # Anchors built in child regions are not in this resolve's layer
        # boxes yet (the runtime assigns their layer afterwards); last
        # frame's surface is authoritative here.
        surface = prevSurface[index]
      if surface != WidgetId():
        for entry in state.externalLayers:
          if entry.key == surface:
            area = entry.panel
            measureMetrics.viewport = area
            break
    let measured = measure(spec.node, nil, measureMetrics)
    let panel = if spec.presentation.external:
                  if spec.presentation.fullscreen and spec.presentation.fullW > 0:
                    rect(area.x, area.y, spec.presentation.fullW,
                      spec.presentation.fullH)
                  else:
                    rect(area.x, area.y, measured.width, measured.height)
                elif spec.fill: area
                else: spec.layerRect(anchor, area, measured.width, measured.height)
    if spec.presentation.external:
      var parentPanel: Rect
      var anchorSurface = WidgetId()
      if spec.presentation.relative:
        if spec.presentation.anchored:
          # x/y are offsets from the parent window's origin: the pane
          # keeps the screen spot it occupied in the UI when it pops out
          parentPanel = rect(spec.presentation.x.float32,
            spec.presentation.y.float32, panel.w, panel.h)
        elif spec.modal:
          parentPanel = rect(viewport.x + (viewport.w - panel.w) / 2,
            viewport.y + (viewport.h - panel.h) / 2, panel.w, panel.h)
        elif state.resolved.hasKey(spec.anchor):
          anchorSurface = state.surfaceOf(spec.anchor)
          if anchorSurface == WidgetId():
            anchorSurface = prevSurface[index]
          if anchorSurface != WidgetId():
            # Anchored inside another external surface: express the anchor
            # relative to that surface's panel, so the renderer can place
            # this layer's own window from the surface window's origin.
            for entry in state.externalLayers:
              if entry.key == anchorSurface:
                let anchorBounds = state.resolved[spec.anchor]
                let localAnchor = rect(anchorBounds.x - entry.panel.x,
                  anchorBounds.y - entry.panel.y, anchorBounds.w, anchorBounds.h)
                # No flip/clamp against the surface panel: this layer gets
                # its own window and may overflow the surface; the renderer
                # clamps it to the monitor instead.
                var localSpec = spec
                localSpec.fitViewport = false
                parentPanel = localSpec.layerRect(localAnchor,
                  rect(0, 0, entry.panel.w, entry.panel.h), panel.w, panel.h)
                break
          else:
            parentPanel = spec.layerRect(state.resolved[spec.anchor], viewport, panel.w, panel.h)
      state.externalLayers.add ExternalLayer(key: spec.key, panel: panel,
        presentation: spec.presentation, nativeTitle: spec.nativeTitle,
        modal: spec.modal, passThrough: spec.passThrough,
        parentPosition: vec2(parentPanel.x, parentPanel.y), surface: anchorSurface)
    var placement: LayoutPlacement[Widget]
    if not spec.node.isEmpty:
      place(spec.node, measured, panel, placement)
    let layer = state.layers.len + 1
    let hit = if spec.modal: viewport
              elif spec.passThrough: rect(panel.x, panel.y, 0, 0)
              else: panel
    for box in placement.boxes:
      if box.id == WidgetId():
        raise newException(ValueError, "declare boxes with a layout state or explicit ID")
      if state.resolved.hasKey(box.id):
        raise newException(ValueError, "duplicate widget ID: " & box.id.widgetIdLabel)
      state.resolved[box.id] = box.bounds
      state.layerOf[box.id] = layer
      placed[box.id] = box
      state.clips.del(box.id)
    for (id, area) in [(spec.key, hit), (spec.panelId, panel)]:
      if id != WidgetId():
        state.resolved[id] = area
        state.layerOf[id] = layer
    state.layers.add LayerInfo(key: spec.key, panelId: spec.panelId,
                               panel: panel, hit: hit, modal: spec.modal, surface: surface)

func layerOf*(state: LayoutState; id: WidgetId): int =
  ## layer that placed it; 0 = main tree
  state.layerOf.getOrDefault(id, 0)

func surfaceOf*(state: LayoutState; id: WidgetId): WidgetId =
  let layer = state.layerOf(id)
  if layer > 0: state.layers[layer - 1].surface else: WidgetId()

func surfaceBounds*(state: LayoutState; surface: WidgetId): Rect =
  if surface == WidgetId(): return state.metrics.viewport
  for entry in state.externalLayers:
    if entry.key == surface: return entry.panel

func topModalLayer*(state: LayoutState): int =
  ## highest modal from last resolve; 0 = none
  for i in countdown(state.layers.high, 0):
    if state.layers[i].modal: return i + 1

func layerCount*(state: LayoutState): int = state.layers.len

func layerKey*(state: LayoutState; layer: int): WidgetId =
  if layer in 1 .. state.layers.len: state.layers[layer - 1].key else: WidgetId()

func layerPanel*(state: LayoutState; key: WidgetId): Option[Rect] =
  for layer in state.layers:
    if layer.key == key: return some(layer.panel)

func occluded*(state: LayoutState; id: WidgetId; x, y: float32): bool =
  ## layer above covers point (or clipped out) - don't take pointer there
  if state.clips.hasKey(id):
    let clip = state.clips[id]
    if not (x >= clip.x and x < clip.x + clip.w and y >= clip.y and y < clip.y + clip.h):
      return true
  for i in state.layerOf(id) ..< state.layers.len:
    let hit = state.layers[i].hit
    if x >= hit.x and x < hit.x + hit.w and y >= hit.y and y < hit.y + hit.h:
      return true

func paintRank*(state: LayoutState; id: WidgetId): tuple[layer, part: int] =
  ## by layer; layer's key/panel paint before its boxes
  let layer = state.layerOf(id)
  if layer > 0:
    let info = state.layers[layer - 1]
    if id == info.key or id == info.panelId: return (layer, 0)
  (layer, 1)

proc confineFocus(state: var LayoutState) =
  let top = state.topModalLayer
  if top == 0: return
  var kept: seq[FocusEntry]
  for entry in state.focus.current:
    if state.layerOf(entry.id) >= top: kept.add entry
  state.focus.current = kept
  if state.focus.id != WidgetId() and state.layerOf(state.focus.id) < top:
    state.focus.setFocus(if kept.len > 0: kept[0].id else: WidgetId())

proc resolve*[Widget](state: var LayoutState; node: LayoutNode[Widget];
                      bounds: Rect; fontSize = state.metrics.fontSize;
                      layers: openArray[LayerSpec[Widget]] = []):
    OrderedTable[WidgetId, PlacedBox[Widget]] =
  ## reuses prev frame's measures/solved lines when inputs unchanged; layers floated, see LayerSpec
  runnableExamples:
    import std/[options, tables]
    var state: LayoutState
    state.beginFrame(rect(0, 0, 160, 32))
    let button = state.box("Save", width = px(72), height = pt(1.5), id = widgetId("save"))
    let label = state.box("Ready", width = fraction(1, 3), height = pt(1.5))
    doAssert state.widgetSize(button.id).get == (72'f32, 24'f32)
    let placed = state.resolve(row([button, label], gap = px(8)))
    doAssert placed[button.id].bounds == rect(0, 0, 72, 32)
  checkBounds(bounds)
  fontSize.checkSize("font size")
  let metrics = LayoutMetrics(viewport: bounds, fontSize: fontSize)
  let measured = measure(node, state.measured, metrics)
  var placement: LayoutPlacement[Widget]
  place(node, measured, rootBounds(node, measured, bounds), placement)
  var resolved: Table[WidgetId, Rect]
  for box in placement.boxes:
    if box.id == WidgetId():
      raise newException(ValueError, "declare boxes with a layout state or explicit ID")
    if resolved.hasKey(box.id):
      raise newException(ValueError, "duplicate widget ID: " & box.id.widgetIdLabel)
    resolved[box.id] = box.bounds
    result[box.id] = box
  state.metrics = metrics
  state.measured = measured
  state.resolved = resolved
  state.placeLayers(layers, bounds, metrics, result)
  state.frameResolved = true
  state.events.finishEventFrame()
  state.confineFocus()
  state.finishFocusFrame()

proc resolve*[Widget](state: var LayoutState; node: LayoutNode[Widget]):
    OrderedTable[WidgetId, PlacedBox[Widget]] =
  state.resolve(node, state.metrics.viewport)

proc resolve*[Widget](state: var LayoutState; node: LayoutNode[Widget];
                      layers: openArray[LayerSpec[Widget]]):
    OrderedTable[WidgetId, PlacedBox[Widget]] =
  state.resolve(node, state.metrics.viewport, layers = layers)

proc layout*[Widget](node: LayoutNode[Widget]; bounds: Rect;
                     fontSize = 16'f32): seq[PlacedBox[Widget]] =
  runnableExamples:
    let toolbar = row([
      box("Back", width = 60, height = 28),
      box("Search", width = 100, height = 28).withSizing(grow = 1)
    ], gap = 8, padding = Insets(left: 6, right: 6))
    let screen = column([toolbar, box("Content").withSizing(grow = 1)], gap = 4)
    let boxes = layout(screen, rect(0, 0, 320, 200))
    doAssert boxes[1].widget == "Search"
    doAssert boxes[1].bounds == rect(74, 0, 240, 28)
    doAssert boxes[2].bounds == rect(0, 32, 320, 168)

  checkBounds(bounds)
  fontSize.checkSize("font size")
  let metrics = LayoutMetrics(viewport: bounds, fontSize: fontSize)
  let measured = measure(node, nil, metrics)
  var placement: LayoutPlacement[Widget]
  place(node, measured, rootBounds(node, measured, bounds), placement)
  move(placement.boxes)

type
  LayoutMemo* = object
    measured: MeasuredLayout

  NodeShape* = object
    isBox*: bool
    width*, height*: Length
    widthFraction*, heightFraction*: bool
    widthSet*, heightSet*: bool
    grow*, shrink*: float32
    limits*: SizeLimits
    padding*: Insets
    overflowX*, overflowY*: OverflowMode

func insetPixels*(insets: Insets; viewport: Rect; fontSize: float32):
    tuple[left, top, right, bottom: float32] =
  (insets.left.pixels(viewport.w, fontSize), insets.top.pixels(viewport.h, fontSize),
   insets.right.pixels(viewport.w, fontSize), insets.bottom.pixels(viewport.h, fontSize))

func nodeShape*[Widget](node: LayoutNode[Widget]): NodeShape =
  result = NodeShape(isBox: node.isBox, grow: node.grow, shrink: node.shrink,
    limits: node.limits)
  let (width, height) = case node:
    of Box(_, _, w, h): (w, h)
    of Container(style, _): (style.width, style.height)
  result.width = width
  result.height = height
  result.widthFraction = width.unit == ContainerFraction
  result.heightFraction = height.unit == ContainerFraction
  result.widthSet = width.unit != Pixels or width.amount > 0
  result.heightSet = height.unit != Pixels or height.amount > 0
  case node:
  of Container(style, _):
    result.padding = style.padding
    result.overflowX = style.overflowX
    result.overflowY = style.overflowY
  else:
    discard

func usesViewport*[Widget](node: LayoutNode[Widget]): bool =
  if node.limits.min.unit == ViewportFraction or
      node.limits.max.unit == ViewportFraction:
    return true
  case node:
  of Box(_, _, w, h):
    if w.unit == ViewportFraction or h.unit == ViewportFraction:
      return true
  of Container(style, children):
    if style.width.unit == ViewportFraction or
        style.height.unit == ViewportFraction or
        style.gap.unit == ViewportFraction or
        style.padding.left.unit == ViewportFraction or
        style.padding.right.unit == ViewportFraction or
        style.padding.top.unit == ViewportFraction or
        style.padding.bottom.unit == ViewportFraction:
      return true
    for child in children:
      if child.usesViewport: return true
  false

func intrinsicOf*(memo: LayoutMemo): WidgetSize =
  ## content size before any explicit width/height override; the
  ## CSS automatic minimum size of this subtree
  if memo.measured == nil: return
  (width: memo.measured.intrinsicWidth, height: memo.measured.intrinsicHeight)

proc measureInto*[Widget](memo: var LayoutMemo; node: LayoutNode[Widget];
                          viewport: Rect; fontSize: float32): WidgetSize =
  checkBounds(viewport)
  fontSize.checkSize("font size")
  memo.measured = measure(node, memo.measured,
    LayoutMetrics(viewport: viewport, fontSize: fontSize))
  (width: memo.measured.width, height: memo.measured.height)

proc placeInto*[Widget](memo: LayoutMemo; node: LayoutNode[Widget]; bounds: Rect):
                        LayoutPlacement[Widget] =
  if memo.measured == nil:
    raise newException(ValueError, "measure a layout before placing it")
  checkBounds(bounds)
  place(node, memo.measured, bounds, result)

proc rootInto*[Widget](memo: LayoutMemo; node: LayoutNode[Widget]; bounds: Rect):
                       LayoutPlacement[Widget] =
  if memo.measured == nil:
    raise newException(ValueError, "measure a layout before placing it")
  checkBounds(bounds)
  place(node, memo.measured, rootBounds(node, memo.measured, bounds), result)

proc placeInto*[Widget](memo: LayoutMemo; node: LayoutNode[Widget]; bounds: Rect;
                        boxes: var seq[PlacedBox[Widget]]) =
  boxes.add memo.placeInto(node, bounds).boxes

proc rootInto*[Widget](memo: LayoutMemo; node: LayoutNode[Widget]; bounds: Rect;
                       boxes: var seq[PlacedBox[Widget]]) =
  boxes.add memo.rootInto(node, bounds).boxes

func replacePlaceholder*[Widget](node: var LayoutNode[Widget]; id: WidgetId;
                                 Replacement: LayoutNode[Widget]): bool =
  case node:
  of Box:
    return false
  of Container(_, children):
    for child in children.mitems:
      var direct = false
      var wrapped = false
      case child:
      of Box(cid, _, _, _):
        direct = cid == id
      of Container(_, grandchildren):
        if grandchildren.len == 1:
          case grandchildren[0]:
          of Box(gid, _, _, _):
            wrapped = gid == id
          else:
            discard
      if direct or wrapped:
        child = Replacement
        return true
      if replacePlaceholder(child, id, Replacement):
        return true

func idScope*(state: LayoutState): string = state.idScope

proc setIdScope*(state: var LayoutState; scope: string) =
  state.idScope = scope

proc setResolved*(state: var LayoutState; id: WidgetId; bounds: Rect) =
  state.resolved[id] = bounds

proc dropResolved*(state: var LayoutState; id: WidgetId) =
  state.resolved.del(id)
  state.clips.del(id)

proc setClip*(state: var LayoutState; id: WidgetId; clip: Option[Rect]) =
  if clip.isSome: state.clips[id] = clip.get
  elif id in state.clips: state.clips.del(id)

func clipOf*(state: LayoutState; id: WidgetId): Option[Rect] =
  if state.clips.hasKey(id): some(state.clips[id])
  else: none(Rect)

func isResolved*(state: LayoutState; id: WidgetId): bool =
  state.resolved.hasKey(id)

proc setMetrics*(state: var LayoutState; viewport: Rect; fontSize: float32) =
  checkBounds(viewport)
  fontSize.checkSize("font size")
  state.metrics = LayoutMetrics(viewport: viewport, fontSize: fontSize)

func viewport*(state: LayoutState): Rect = state.metrics.viewport

func fontSize*(state: LayoutState): float32 = state.metrics.fontSize

proc placeIncrementalLayers*[Widget](state: var LayoutState;
                                     layers: openArray[LayerSpec[Widget]]):
    OrderedTable[WidgetId, PlacedBox[Widget]] =
  for id in state.layerBoxes:
    state.resolved.del(id)
  state.layerBoxes.setLen(0)
  state.placeLayers(layers, state.metrics.viewport, state.metrics, result)
  for id in state.layerOf.keys:
    state.layerBoxes.add id

proc setLayerOf*(state: var LayoutState; id: WidgetId; layer: int) =
  if layer > 0: state.layerOf[id] = layer
  else: state.layerOf.del(id)

proc finishIncrementalFrame*(state: var LayoutState) =
  state.frameResolved = true
  state.events.finishEventFrame()
  state.confineFocus()
  state.finishFocusFrame()

func eventMark*(state: LayoutState): int = state.events.liveCount

func eventsHandledSince*(state: LayoutState; mark: int): bool =
  state.events.handledSince(mark)

type FocusStop* = tuple[id: WidgetId, tabIndex: int]

func focusMark*(state: LayoutState): int = state.focus.current.len

func focusSince*(state: LayoutState; mark: int): seq[FocusStop] =
  for i in mark ..< state.focus.current.len:
    result.add state.focus.current[i]

proc appendFocus*(state: var LayoutState; stops: openArray[FocusStop]) =
  for stop in stops:
    state.focus.current.add stop

proc setFocusOrder*(state: var LayoutState; stops: sink seq[FocusStop]) =
  state.focus.current = stops


proc hash*[Widget](node: LayoutNode[Widget]): Hash =
  var h: Hash = hash((node.grow, node.shrink)) !& hash(node.limits)
  case node:
  of Box(id, widget, w, hgt):
    h = h !& 1 !& hash(id) !& hash(w) !& hash(hgt)
    when compiles(hash(widget)):
      h = h !& hash(widget)
  of Container(style, children):
    h = h !& 2 !& hash(style)
    for child in children:
      h = h !& hash(child)
  !$h
