import std/hashes
import ./layouts
import ../drawing/artist2d

export layouts, artist2d, hashes

type
  DrawArea* = object
    x*, y*: float32
    width*, height*: float32 = 1
    offsetX*, offsetY*, offsetWidth*, offsetHeight*: float32

  DrawCommand* = object
    area*: DrawArea
    options*: DrawOptions
    signature*: Hash
    case
    of PaintRect, PaintEllipse, PaintCircle:
      fill*: Color
    of OutlineRect, OutlineEllipse, OutlineCircle:
      stroke*: Color
      thickness*: float32 = 1
    of PaintRoundedRect:
      roundedFill*: Color
      radius*: float32
    of OutlineRoundedRect:
      roundedStroke*: Color
      cornerRadius*: float32
      roundedThickness*: float32 = 1
    of PaintArc:
      arcFill*: Color
      startAngle*, sweepAngle*: float32
    of OutlineArc:
      arcStroke*: Color
      strokeStart*, strokeSweep*: float32
      arcThickness*: float32 = 1
    of PaintLine:
      lineFrom*, lineTo*: Vec2
      lineColor*: Color
      lineThickness*: float32 = 1
    of PaintTriangle, OutlineTriangle:
      corners*: array[3, Vec2]
      triangleColor*: Color
      triangleThickness*: float32 = 1
    of PaintPolygon, OutlinePolygon, PaintPolyline:
      points*: seq[Vec2]
      pathColor*: Color
      pathThickness*: float32 = 1
    of BlitTexture:
      texture*: Texture2D
    of BlitSprite:
      sprite*: Sprite
    of BlitCanvas:
      canvas*: Canvas
    of PaintMesh:
      vertices*: seq[Vertex2D]
      indices*: seq[uint32]
      meshTexture*: Texture2D
    of PaintRoundedShadow:
      shadowFill*: Color
      shadowRadius*: float32
      shadowBlur*: float32
      shadowOffset*: Vec2
    of CustomDraw:
      paint*: proc(artist: Artist2D; bounds: Rect; options: DrawOptions) {.closure.}

  DrawRun = object
    widget: WidgetId
    absolute: bool
    bounds: Rect
    stop: int

  DrawPlacement* = object
    area*: Rect
    shown*: Rect
    extent*: Rect
      ## Paint bounds including bleed past area (a soft shadow reaches
      ## blur radii beyond its panel). Damage and replay clipping use
      ## extent; shown stays the clipped area itself.
    rank*: tuple[layer, part: int]
    visible*: bool
    signature*: Hash
    key*: Hash
    stroke*: float32
    volatile*: bool

  DrawItemKind* = enum
    CommandItem, ChildItem

  DrawQueue* = object
    commands: seq[DrawCommand]
    runs: seq[DrawRun]
    children: seq[tuple[at, child: int]]
    placements: seq[DrawPlacement]
    needsLayout: bool
    pathScratch: seq[Vec2]
    meshScratch: seq[Vertex2D]
    occurrencesScratch: seq[tuple[key: Hash, count: int]]

func insetArea*(left, top, right, bottom: float32): DrawArea =
  DrawArea(offsetX: left, offsetY: top,
    offsetWidth: -left - right, offsetHeight: -top - bottom)

func localArea*(bounds: Rect): DrawArea =
  DrawArea(width: 0, height: 0, offsetX: bounds.x, offsetY: bounds.y,
    offsetWidth: bounds.w, offsetHeight: bounds.h)

func resolve*(area: DrawArea; bounds: Rect): Rect {.inline.} =
  rect(bounds.x + area.x * bounds.w + area.offsetX,
       bounds.y + area.y * bounds.h + area.offsetY,
       bounds.w * area.width + area.offsetWidth,
       bounds.h * area.height + area.offsetHeight)

proc clear*(queue: var DrawQueue) =
  queue.commands.setLen(0)
  queue.runs.setLen(0)
  queue.children.setLen(0)
  queue.placements.setLen(0)
  queue.needsLayout = false

func len*(queue: DrawQueue): int {.inline.} =
  queue.commands.len

func `[]`*(queue: DrawQueue; index: int): lent DrawCommand {.inline.} =
  queue.commands[index]

func childCount*(queue: DrawQueue): int {.inline.} =
  queue.children.len

func placement*(queue: DrawQueue; index: int): lent DrawPlacement {.inline.} =
  queue.placements[index]

func placed*(queue: DrawQueue): bool {.inline.} =
  queue.placements.len == queue.commands.len

func hashRect(r: Rect): Hash = hash((r.x, r.y, r.w, r.h))

proc clipPlacements*(queue: var DrawQueue; clip: Rect) =
  for p in queue.placements.mitems:
    if not p.visible or p.rank.layer != 0: continue
    let x0 = max(p.area.x, clip.x)
    let y0 = max(p.area.y, clip.y)
    let x1 = min(p.area.x + p.area.w, clip.x + clip.w)
    let y1 = min(p.area.y + p.area.h, clip.y + clip.h)
    let ex0 = max(p.extent.x, clip.x)
    let ey0 = max(p.extent.y, clip.y)
    let ex1 = min(p.extent.x + p.extent.w, clip.x + clip.w)
    let ey1 = min(p.extent.y + p.extent.h, clip.y + clip.h)
    if ex1 <= ex0 or ey1 <= ey0:
      p.visible = false
    else:
      p.shown = rect(x0, y0, max(x1 - x0, 0'f32), max(y1 - y0, 0'f32))
      p.extent = rect(ex0, ey0, ex1 - ex0, ey1 - ey0)
      p.signature = !$(p.signature !& hashRect(p.shown) !& hashRect(p.extent))

proc takePlacements*(queue: var DrawQueue): seq[DrawPlacement] =
  result = move queue.placements
  queue.placements = @[]

proc enqueue*(queue: var DrawQueue; widget: WidgetId; command: sink DrawCommand) =
  if widget == default(WidgetId):
    raise newException(ValueError, "draw commands require a widget ID")
  queue.needsLayout = true
  if queue.runs.len == 0 or queue.runs[^1].absolute or queue.runs[^1].widget != widget or
      (queue.children.len > 0 and queue.children[^1].at == queue.commands.len):
    queue.runs.add DrawRun(widget: widget)
  queue.commands.add command
  queue.runs[^1].stop = queue.commands.len

proc enqueue*[Widget](queue: var DrawQueue; widget: LayoutNode[Widget];
                      command: sink DrawCommand) =
  queue.enqueue(widget.id, command)

proc enqueue*(queue: var DrawQueue; bounds: Rect; command: sink DrawCommand) =
  if queue.runs.len == 0 or not queue.runs[^1].absolute or queue.runs[^1].bounds != bounds or
      (queue.children.len > 0 and queue.children[^1].at == queue.commands.len):
    queue.runs.add DrawRun(absolute: true, bounds: bounds)
  queue.commands.add command
  queue.runs[^1].stop = queue.commands.len

proc addChild*(queue: var DrawQueue; child: int) =
  queue.children.add (queue.commands.len, child)

proc insert*(queue: var DrawQueue; at: int; widget: WidgetId;
             command: sink DrawCommand) =
  ## Insert a command before the command at index "at", shifting later
  ## commands and child regions back one slot. For backgrounds whose
  ## size is only known after their content was built (and entered
  ## regions in this queue): the background still replays underneath
  ## that content. Runs are rebuilt from per-command owners so the
  ## grouping stays exact after the shift.
  if widget == default(WidgetId):
    raise newException(ValueError, "draw commands require a widget ID")
  let at = clamp(at, 0, queue.commands.len)
  var owners = newSeq[tuple[widget: WidgetId, absolute: bool, bounds: Rect]](
    queue.commands.len)
  var first = 0
  for run in queue.runs:
    for index in first ..< min(run.stop, owners.len):
      owners[index] = (run.widget, run.absolute, run.bounds)
    first = run.stop
  queue.commands.insert(command, at)
  if queue.placements.len == owners.len:
    queue.placements.insert(DrawPlacement(), at)
  owners.insert((widget, false, Rect()), at)
  queue.runs.setLen(0)
  var index = 0
  while index < owners.len:
    var stop = index + 1
    while stop < owners.len and owners[stop].widget == owners[index].widget and
        owners[stop].absolute == owners[index].absolute and
        owners[stop].bounds == owners[index].bounds:
      inc stop
    queue.runs.add DrawRun(widget: owners[index].widget,
      absolute: owners[index].absolute, bounds: owners[index].bounds,
      stop: stop)
    index = stop
  for child in queue.children.mitems:
    if child.at >= at: inc child.at
  queue.needsLayout = true

iterator items*(queue: DrawQueue): tuple[kind: DrawItemKind, index: int] =
  var next = 0
  for i in 0 .. queue.commands.len:
    while next < queue.children.len and queue.children[next].at == i:
      yield (ChildItem, queue.children[next].child)
      inc next
    if i < queue.commands.len:
      yield (CommandItem, i)

func hashOptions(options: DrawOptions): Hash =
  var h: Hash = 0
  h = h !& hash(options.rotation)
  h = h !& hash(options.origin.isSome)
  if options.origin.isSome:
    h = h !& hash(options.origin.get.x) !& hash(options.origin.get.y)
  h = h !& hash(options.flipX) !& hash(options.flipY)
  h = h !& hash(options.tint.isSome)
  if options.tint.isSome:
    let tint = options.tint.get
    h = h !& hash((tint.r, tint.g, tint.b, tint.a))
  h = h !& hash(options.filter.isSome)
  if options.filter.isSome:
    h = h !& hash(ord(options.filter.get))
  for v in options.params:
    h = h !& hash((v.x, v.y, v.z, v.w))
  !$h

func hashColor(c: Color): Hash = hash((c.r, c.g, c.b, c.a))

func hashPoints(points: openArray[Vec2]): Hash =
  var h: Hash = 0
  for p in points:
    h = h !& hash((p.x, p.y))
  !$h

proc contentHash(command: DrawCommand): tuple[hash: Hash, volatile: bool] =
  var h: Hash = hashOptions(command.options)
  var volatile = command.options.shader != nil
  case command
  of PaintRect(fill):
    h = h !& 1 !& hashColor(fill)
  of PaintEllipse(fill):
    h = h !& 2 !& hashColor(fill)
  of PaintCircle(fill):
    h = h !& 3 !& hashColor(fill)
  of OutlineRect(stroke, thickness):
    h = h !& 4 !& hashColor(stroke) !& hash(thickness)
  of OutlineEllipse(stroke, thickness):
    h = h !& 5 !& hashColor(stroke) !& hash(thickness)
  of OutlineCircle(stroke, thickness):
    h = h !& 6 !& hashColor(stroke) !& hash(thickness)
  of PaintRoundedRect(fill, radius):
    h = h !& 7 !& hashColor(fill) !& hash(radius)
  of OutlineRoundedRect(stroke, radius, thickness):
    h = h !& 8 !& hashColor(stroke) !& hash(radius) !& hash(thickness)
  of PaintArc(fill, start, sweep):
    h = h !& 9 !& hashColor(fill) !& hash(start) !& hash(sweep)
  of OutlineArc(stroke, start, sweep, thickness):
    h = h !& 10 !& hashColor(stroke) !& hash(start) !& hash(sweep) !& hash(thickness)
  of PaintLine(a, b, paint, thickness):
    h = h !& 11 !& hash((a.x, a.y, b.x, b.y)) !& hashColor(paint) !& hash(thickness)
  of PaintTriangle(points, paint):
    h = h !& 12 !& hashPoints(points) !& hashColor(paint)
  of OutlineTriangle(points, paint, thickness):
    h = h !& 13 !& hashPoints(points) !& hashColor(paint) !& hash(thickness)
  of PaintPolygon(points, paint):
    h = h !& 14 !& hashPoints(points) !& hashColor(paint)
  of OutlinePolygon(points, paint, thickness):
    h = h !& 15 !& hashPoints(points) !& hashColor(paint) !& hash(thickness)
  of PaintPolyline(points, paint, thickness):
    h = h !& 16 !& hashPoints(points) !& hashColor(paint) !& hash(thickness)
  of BlitTexture:
    h = h !& 17
    volatile = true
  of BlitSprite(sprite):
    h = h !& 18 !& hash((sprite.region.x, sprite.region.y, sprite.region.w, sprite.region.h))
    volatile = true
  of BlitCanvas:
    h = h !& 19
    volatile = true
  of PaintMesh(vertices, indices, texture):
    h = h !& 20
    volatile = volatile or texture != nil
    for v in vertices:
      h = h !& hash((v.position.x, v.position.y, v.uv.x, v.uv.y)) !& hashColor(v.color)
    for i in indices:
      h = h !& hash(i)
  of CustomDraw:
    h = h !& 21
    volatile = true
  of PaintRoundedShadow(fill, radius, blur, offset):
    h = h !& 22 !& hashColor(fill) !& hash(radius) !& hash(blur) !&
      hash((offset.x, offset.y))
  if command.signature != 0:
    h = h !& command.signature
    volatile = false
  (!$h, volatile)


proc place*(queue: var DrawQueue; state: LayoutState) =
  queue.placements.setLen(queue.commands.len)
  var first = 0
  queue.occurrencesScratch.setLen(0)
  template occurrences: untyped = queue.occurrencesScratch
  for run in queue.runs:
    let destination = if run.absolute: some(run.bounds) else: state.widgetBounds(run.widget)
    let rank = if run.absolute: (0, 1) else: state.paintRank(run.widget)
    let target = if run.absolute: hashRect(run.bounds) else: hash(run.widget)
    var occurrence = 0
    for entry in occurrences.mitems:
      if entry.key == target:
        occurrence = entry.count
        entry.count += run.stop - first
        break
    if occurrence == 0:
      occurrences.add (target, run.stop - first)
    for index in first ..< run.stop:
      var placement = DrawPlacement(rank: rank,
        key: !$(target !& hash(occurrence + index - first)))
      if destination.isSome:
        let bounds = destination.get
        if bounds.w > 0 and bounds.h > 0:
          let area = queue.commands[index].area.resolve(bounds)
          if area.w > 0 and area.h > 0:
            placement.area = area
            placement.shown = area
            placement.extent = area
            placement.visible = true
      case queue.commands[index]
      of OutlineRect(ink, thickness):
        placement.stroke = thickness
      of OutlineRoundedRect(ink, radius, thickness):
        placement.stroke = max(thickness, radius)
      of PaintRoundedShadow(ink, radius, blur, offset):
        if placement.visible:
          let reach = blur * 3 + 4'f32
          placement.extent = rect(
            placement.area.x + offset.x - reach,
            placement.area.y + offset.y - reach,
            placement.area.w + 2 * reach,
            placement.area.h + 2 * reach)
      else: discard
      if placement.visible:
        let content = contentHash(queue.commands[index])
        placement.signature = !$(content.hash !& hashRect(placement.area) !& hash(rank))
        placement.volatile = content.volatile
      queue.placements[index] = placement
    first = run.stop

iterator resolvedDraws*(queue: DrawQueue; state: LayoutState):
    tuple[index: int, bounds: Rect] =
  if queue.needsLayout and not state.layoutResolved:
    raise newException(ValueError, "resolve the current UI layout before drawing")
  var starts = newSeq[int](queue.runs.len)
  var order = newSeq[int](queue.runs.len)
  var ranks = newSeq[tuple[layer, part: int]](queue.runs.len)
  var first = 0
  for i, run in queue.runs:
    starts[i] = first
    first = run.stop
    order[i] = i
    ranks[i] = if run.absolute: (0, 1) else: state.paintRank(run.widget)
  if state.layerCount > 0:
    for i in 1 ..< order.len:
      var j = i
      while j > 0 and ranks[order[j - 1]] > ranks[order[j]]:
        swap(order[j - 1], order[j])
        dec j
  for runIndex in order:
    let run = queue.runs[runIndex]
    let destination = if run.absolute: some(run.bounds) else: state.widgetBounds(run.widget)
    if destination.isSome:
      let bounds = destination.get
      if bounds.w > 0 and bounds.h > 0:
        for index in starts[runIndex] ..< run.stop:
          let area = queue.commands[index].area.resolve(bounds)
          if area.w > 0 and area.h > 0:
            yield (index, area)

func inArea(point: Vec2; bounds: Rect): Vec2 {.inline.} =
  bounds.xy + point * bounds.wh

proc paint*(queue: var DrawQueue; index: int; bounds: Rect; artist: Artist2D) =
  template options: untyped = queue.commands[index].options
  case queue.commands[index]
  of PaintRect(fill):
    artist.fillRect(bounds, fill, options)
  of OutlineRect(stroke, thickness):
    artist.strokeRect(bounds, stroke, thickness, options)
  of PaintRoundedRect(fill, radius):
    artist.fillRoundedRect(bounds, radius, fill, options)
  of OutlineRoundedRect(stroke, radius, thickness):
    artist.strokeRoundedRect(bounds, radius, stroke, thickness, options)
  of PaintEllipse(fill):
    artist.fillEllipse(bounds.xy + bounds.wh * 0.5'f32, bounds.wh * 0.5'f32, fill, options)
  of OutlineEllipse(stroke, thickness):
    artist.strokeEllipse(bounds.xy + bounds.wh * 0.5'f32, bounds.wh * 0.5'f32,
      stroke, thickness, options)
  of PaintCircle(fill):
    artist.fillCircle(circle(bounds.xy + bounds.wh * 0.5'f32,
      min(bounds.w, bounds.h) * 0.5'f32), fill, options)
  of OutlineCircle(stroke, thickness):
    artist.strokeCircle(circle(bounds.xy + bounds.wh * 0.5'f32,
      min(bounds.w, bounds.h) * 0.5'f32), stroke, thickness, options)
  of PaintArc(fill, start, sweep):
    artist.fillArc(circle(bounds.xy + bounds.wh * 0.5'f32,
      min(bounds.w, bounds.h) * 0.5'f32), start, sweep, fill, options)
  of OutlineArc(stroke, start, sweep, thickness):
    artist.strokeArc(circle(bounds.xy + bounds.wh * 0.5'f32,
      min(bounds.w, bounds.h) * 0.5'f32), start, sweep, stroke, thickness, options)
  of PaintLine(a, b, paint, thickness):
    artist.drawLine(segment(a.inArea(bounds), b.inArea(bounds)), paint, thickness, options)
  of PaintTriangle(points, paint):
    artist.fillTriangle(points[0].inArea(bounds), points[1].inArea(bounds),
      points[2].inArea(bounds), paint, options)
  of OutlineTriangle(points, paint, thickness):
    artist.strokeTriangle(points[0].inArea(bounds), points[1].inArea(bounds),
      points[2].inArea(bounds), paint, thickness, options)
  of {PaintPolygon, OutlinePolygon, PaintPolyline}(points, paint, thickness):
    queue.pathScratch.setLen(points.len)
    for i, point in points:
      queue.pathScratch[i] = point.inArea(bounds)
    case queue.commands[index]
    of PaintPolygon:
      artist.fillPolygon(queue.pathScratch, paint, options)
    of OutlinePolygon:
      artist.strokePolygon(queue.pathScratch, paint, thickness, options)
    else:
      artist.drawPolyline(queue.pathScratch, paint, thickness, options)
  of BlitTexture(texture):
    artist.draw(texture, bounds, options)
  of BlitSprite(sprite):
    artist.draw(sprite, bounds, options)
  of BlitCanvas(canvas):
    artist.draw(canvas, bounds, options)
  of PaintMesh(vertices, indices, texture):
    queue.meshScratch.setLen(vertices.len)
    for i, vertex in vertices:
      queue.meshScratch[i] = vertex
      queue.meshScratch[i].position = vertex.position.inArea(bounds)
    artist.drawMesh(queue.meshScratch, indices, texture, options)
  of PaintRoundedShadow(fill, radius, blur, offset):
    artist.fillRoundedRectShadow(bounds, radius, blur, fill, offset, options)
  of CustomDraw(paint):
    let callback = paint
    if callback != nil:
      callback(artist, bounds, options)

proc paint*(queue: var DrawQueue; index: int; artist: Artist2D) =
  let placement = queue.placements[index]
  if placement.visible:
    queue.paint(index, placement.area, artist)

proc submit*(queue: var DrawQueue; state: LayoutState; artist: Artist2D) =
  for index, bounds in queue.resolvedDraws(state):
    queue.paint(index, bounds, artist)
