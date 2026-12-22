func cross(a, b: Vec2): float32 = a.x * b.y - a.y * b.x

type Pose = object
  origin: Vec2
  cosine, sine, sx, sy: float32

func pose(bounds: bumpy.Rect; options: DrawOptions; flipGeometry: bool): Pose =
  let local = options.origin.get(bounds.wh * 0.5'f32)
  Pose(origin: bounds.xy + local,
    cosine: cos(options.rotation), sine: sin(options.rotation),
    sx: (if flipGeometry and options.flipX: -1'f32 else: 1'f32),
    sy: (if flipGeometry and options.flipY: -1'f32 else: 1'f32))

func apply(transform: Pose; point: Vec2): Vec2 =
  let x = (point.x - transform.origin.x) * transform.sx
  let y = (point.y - transform.origin.y) * transform.sy
  vec2(transform.origin.x + x * transform.cosine - y * transform.sine,
       transform.origin.y + x * transform.sine + y * transform.cosine)

const quadIndices = [0'u32, 1, 2, 0, 2, 3]

func corners(rect: bumpy.Rect): array[4, Vec2] =
  let right = rect.x + rect.w
  let bottom = rect.y + rect.h
  [vec2(rect.x, rect.y), vec2(right, rect.y), vec2(right, bottom), vec2(rect.x, bottom)]

func pointBounds(points: openArray[Vec2]): bumpy.Rect =
  var low = points[0]
  var high = low
  for p in points:
    low = min(low, p)
    high = max(high, p)
  rect(low, high - low)

proc solid(artist: Artist2D; point: Vec2; color: chroma.Color) {.inline.} =
  artist.vertices.add Vertex2D(position: point, uv: vec2(0.5, 0.5), color: color,
    bounds: vec4(0.5))

func shapeColor(color: chroma.Color; options: DrawOptions): chroma.Color =
  premultiply(modulate(color, options.tint.get(white2D)))

proc emitShape(artist: Artist2D; points: openArray[Vec2]; indices: openArray[uint32];
               bounds: bumpy.Rect; color: chroma.Color; options: DrawOptions;
               blend = true) =
  artist.requireFrame()
  artist.startBatch(artist.white, options, indices.len, blend)
  let base = uint32(artist.vertices.len)
  let tint = shapeColor(color, options)
  if options.rotation == 0 and not options.flipX and not options.flipY:
    for point in points: artist.solid(point, tint)
  else:
    let transform = pose(bounds, options, true)
    for point in points: artist.solid(transform.apply(point), tint)
  for index in indices: artist.indices.add base + index

proc convexFan(artist: Artist2D; points: openArray[Vec2]; bounds: bumpy.Rect;
               color: chroma.Color; options: DrawOptions) =
  if points.len < 3: return
  artist.startBatch(artist.white, options, (points.len - 2) * 3)
  let base = uint32(artist.vertices.len)
  let tint = shapeColor(color, options)
  let transform = pose(bounds, options, true)
  for point in points: artist.solid(transform.apply(point), tint)
  for index in 1 ..< points.high:
    artist.indices.add base
    artist.indices.add base + uint32(index)
    artist.indices.add base + uint32(index + 1)

proc sdfEligible(artist: Artist2D; options: DrawOptions): bool =
  artist.builtinSdf != nil and options.shader == nil and
    options.rotation == 0 and not options.flipX and not options.flipY

proc emitSdfSegment(artist: Artist2D; a, b: Vec2; thickness: float32;
                    ink: chroma.Color; options: DrawOptions) =
  ## One stroke segment as an SDF capsule quad: uv carries segment-local
  ## coordinates (along/across), bounds pack the stadium shape, so the
  ## fragment ramp anti-aliases the whole stroke, joins included.
  let delta = b - a
  let length = delta.length
  if length <= 0 or not (thickness > 0):
    return
  let dir = delta / length
  let perp = vec2(-dir.y, dir.x)
  let reach = thickness / 2
  let pixel = artist.logicalPixelSize()
  let margin = 1.5'f32 * max(pixel.x, pixel.y)
  let center = (a + b) * 0.5'f32
  let along = length / 2 + reach + margin
  let across = reach + margin
  var opts = options
  opts.shader = artist.builtinSdf
  artist.startBatch(artist.white, opts, quadIndices.len)
  let base = uint32(artist.vertices.len)
  let tint = shapeColor(ink, options)
  let shape = vec4(length / 2 + reach, reach, reach, 0'f32)
  let start = center - dir * along
  let finish = center + dir * along
  let corners = [
    (start + perp * across, vec2(-along, across)),
    (start - perp * across, vec2(-along, -across)),
    (finish - perp * across, vec2(along, -across)),
    (finish + perp * across, vec2(along, across))]
  for i in 0 ..< corners.len:
    let (corner, uv) = corners[i]
    artist.vertices.add Vertex2D(position: corner, uv: uv, color: tint,
      bounds: shape)
  for index in quadIndices: artist.indices.add base + index

proc strokePath(artist: Artist2D; points: openArray[Vec2]; closed: bool;
                thickness: float32; color: chroma.Color; options: DrawOptions) =
  artist.requireFrame()
  if points.len < 2 or not (thickness > 0): return
  let count = if closed: points.len else: points.len - 1
  if artist.sdfEligible(options):
    for i in 0 ..< count:
      artist.emitSdfSegment(points[i], points[(i + 1) mod points.len],
        thickness, color, options)
    return
  artist.strokeEdges.setLen(count)
  for i in 0 ..< count:
    let a = points[i]
    let b = points[(i + 1) mod points.len]
    let delta = b - a
    let segmentLength = delta.length
    let normal = if segmentLength > 0: vec2(-delta.y, delta.x) * (thickness / (2 * segmentLength))
                 else: vec2(0, 0)
    artist.strokeEdges[i] = (a + normal, a - normal, b + normal, b - normal)
  let joins = if closed: count else: count - 1
  let transform = pose(pointBounds(points), options, true)
  let tint = shapeColor(color, options)
  let firstIndex = artist.indices.len
  artist.startBatch(artist.white, options, count * 6)
  for i in 0 ..< joins:
    let next = (i + 1) mod count
    let corner = points[next]
    let incoming = corner - points[i]
    let outgoing = points[(next + 1) mod points.len] - corner
    let turn = cross(incoming, outgoing)
    if turn == 0: continue
    let a = addr artist.strokeEdges[i]
    let b = addr artist.strokeEdges[next]
    let insideA = if turn > 0: a.leftEnd else: a.rightEnd
    let insideB = if turn > 0: b.leftStart else: b.rightStart
    let distance = cross(insideB - insideA, outgoing) / turn
    let inner = insideA + incoming * distance
    let innerOffset = inner - corner
    let safeInner = if dot(innerOffset, innerOffset) <= thickness * thickness * 4: inner
                    else: corner
    let outsideA = if turn > 0: a.rightEnd else: a.leftEnd
    let outsideB = if turn > 0: b.rightStart else: b.leftStart
    if turn > 0:
      a.leftEnd = safeInner
      b.leftStart = safeInner
    else:
      a.rightEnd = safeInner
      b.rightStart = safeInner
    let base = uint32(artist.vertices.len)
    for point in [outsideA, outsideB, safeInner]: artist.solid(transform.apply(point), tint)
    artist.indices.add [base, base + 1, base + 2]
  artist.batches[^1].count += uint32(artist.indices.len - firstIndex)
  for edge in artist.strokeEdges:
    let base = uint32(artist.vertices.len)
    for point in [edge.leftStart, edge.rightStart, edge.rightEnd, edge.leftEnd]:
      artist.solid(transform.apply(point), tint)
    for index in quadIndices: artist.indices.add base + index

func orientation(a, b, c: Vec2): float32 = cross(b - a, c - a)

func within(a, b, p: Vec2): bool =
  p.x >= min(a.x, b.x) and p.x <= max(a.x, b.x) and
    p.y >= min(a.y, b.y) and p.y <= max(a.y, b.y)

func intersects(a, b, c, d: Vec2): bool =
  let x = orientation(a, b, c)
  let y = orientation(a, b, d)
  let u = orientation(c, d, a)
  let v = orientation(c, d, b)
  (x * y < 0 and u * v < 0) or (x == 0 and within(a, b, c)) or
    (y == 0 and within(a, b, d)) or (u == 0 and within(c, d, a)) or
    (v == 0 and within(c, d, b))

proc curveSegments(artist: Artist2D; radius, sweep: float32): int =
  let target = artist.passes[^1].target
  var scale = 1'f32
  if target == nil:
    let transform = artist.curveScale
    scale = max(transform.x, transform.y)
  let estimate = abs(sweep) * sqrt(radius * scale * 0.5'f32)
  clamp(int(min(128'f32, estimate + 1)), 8, 128)

proc ellipsePath(artist: Artist2D; center, radius: Vec2; start, sweep: float32;
                 closed: bool; addCenter = false) =
  let segments = artist.curveSegments(max(radius.x, radius.y), sweep)
  artist.path.setLen(0)
  if addCenter: artist.path.add center
  if closed:
    if artist.curves[segments].len == 0:
      for i in 0 ..< segments:
        let angle = float32(i) * float32(TAU) / float32(segments)
        artist.curves[segments].add vec2(cos(angle), sin(angle))
    for unit in artist.curves[segments]:
      artist.path.add vec2(center.x + radius.x * unit.x, center.y + radius.y * unit.y)
  else:
    for i in 0 .. segments:
      let angle = start + sweep * float32(i) / float32(segments)
      artist.path.add vec2(center.x + radius.x * cos(angle), center.y + radius.y * sin(angle))

func ellipseBounds(center, radius: Vec2): bumpy.Rect =
  rect(center.x - radius.x, center.y - radius.y, radius.x * 2, radius.y * 2)

proc roundedPath(artist: Artist2D; rect: bumpy.Rect; radius: float32) =
  let r = min(radius, min(rect.w, rect.h) / 2)
  let segments = artist.curveSegments(r, float32(PI / 2))
  let centers = [vec2(rect.x + rect.w - r, rect.y + r),
    vec2(rect.x + rect.w - r, rect.y + rect.h - r),
    vec2(rect.x + r, rect.y + rect.h - r), vec2(rect.x + r, rect.y + r)]
  artist.path.setLen(0)
  for corner, center in centers:
    for segment in 0 .. segments:
      let angle = float32(PI / 2) * (float32(corner - 1) + float32(segment) / float32(segments))
      let point = center + vec2(cos(angle), sin(angle)) * r
      if artist.path.len == 0 or artist.path[^1] != point: artist.path.add point
  if artist.path.len > 1 and artist.path[^1] == artist.path[0]:
    artist.path.setLen(artist.path.len - 1)

func triangulatePolygon(points: openArray[Vec2]): seq[uint32] =
  if points.len < 3: return
  var ring = newSeqOfCap[int](points.len)
  for i, point in points:
    if ring.len == 0 or points[ring[^1]] != point: ring.add i
  if ring.len > 1 and points[ring[0]] == points[ring[^1]]: ring.setLen(ring.len - 1)
  if ring.len < 3: return
  var area: float32
  for i in 0 ..< ring.len:
    let next = (i + 1) mod ring.len
    let a = points[ring[i]]
    let b = points[ring[next]]
    area += cross(a, b)
    for j in i + 1 ..< ring.len:
      let tail = (j + 1) mod ring.len
      if j != next and tail != i and intersects(a, b, points[ring[j]], points[ring[tail]]):
        raise newException(ValueError, "Polygon edges intersect")
  if area == 0: return
  let winding = if area > 0: 1'f32 else: -1'f32
  result = newSeqOfCap[uint32]((ring.len - 2) * 3)
  while ring.len >= 3:
    var removed = false
    for i in 0 ..< ring.len:
      let previous = ring[(i + ring.high) mod ring.len]
      let current = ring[i]
      let next = ring[(i + 1) mod ring.len]
      let a = points[previous]
      let b = points[current]
      let c = points[next]
      let turn = winding * orientation(a, b, c)
      if turn == 0 and within(a, c, b):
        ring.delete(i)
        removed = true
        break
      if turn <= 0: continue
      var contains = false
      for index in ring:
        if index == previous or index == current or index == next: continue
        let point = points[index]
        if winding * orientation(a, b, point) >= 0 and
            winding * orientation(b, c, point) >= 0 and
            winding * orientation(c, a, point) >= 0:
          contains = true
          break
      if contains: continue
      result.add [uint32(previous), uint32(current), uint32(next)]
      ring.delete(i)
      removed = true
      break
    if not removed: raise newException(ValueError, "Invalid polygon")

# sdf constants ride in the vertex bounds, not fragment uniforms, so
# consecutive shapes still batch. rotated/flipped/custom draws: polygon paths.

proc aaMargin(artist: Artist2D): float32 =
  ## 1.5 * pixel: the ramp needs 0.5px past the edge, the quad gets 3x
  ## that so fwidth never samples off it.
  let pixel = artist.logicalPixelSize()
  1.5'f32 * max(pixel.x, pixel.y)

proc outset(area: bumpy.Rect; margin: float32): bumpy.Rect =
  rect(area.x - margin, area.y - margin,
       area.w + 2 * margin, area.h + 2 * margin)

proc clampedRadius(area: bumpy.Rect; radius: float32): float32 =
  max(0'f32, min(radius, min(area.w, area.h) * 0.5'f32))

proc emitSdfQuad(artist: Artist2D; quad: bumpy.Rect; center: Vec2; shape: Vec4;
                 ink: chroma.Color; options: DrawOptions) =
  var opts = options
  opts.shader = artist.builtinSdf
  artist.startBatch(artist.white, opts, quadIndices.len)
  let base = uint32(artist.vertices.len)
  let tint = shapeColor(ink, options)
  for corner in corners(quad):
    artist.vertices.add Vertex2D(position: corner, uv: corner - center,
      color: tint, bounds: shape)
  for index in quadIndices: artist.indices.add base + index

proc fillRoundedRectSdf(artist: Artist2D; area: bumpy.Rect; radius: float32;
                        ink: chroma.Color; options: DrawOptions) =
  if not (area.w > 0 and area.h > 0): return
  let half = area.wh * 0.5'f32
  artist.emitSdfQuad(area.outset(artist.aaMargin()), area.xy + half,
    vec4(half.x, half.y, area.clampedRadius(radius), 0), ink, options)

proc strokeRoundedRectSdf(artist: Artist2D; area: bumpy.Rect; radius: float32;
                          thickness: float32; ink: chroma.Color;
                          options: DrawOptions) =
  if not (area.w > 0 and area.h > 0) or not (thickness > 0): return
  let half = area.wh * 0.5'f32
  let reach = thickness * 0.5'f32
  artist.emitSdfQuad(area.outset(reach + artist.aaMargin()), area.xy + half,
    vec4(half.x, half.y, area.clampedRadius(radius), reach), ink, options)

proc fillEllipseSdf(artist: Artist2D; center, radii: Vec2;
                    ink: chroma.Color; options: DrawOptions) =
  if not (radii.x > 0 and radii.y > 0): return
  artist.emitSdfQuad(ellipseBounds(center, radii).outset(artist.aaMargin()),
    center, vec4(radii.x, radii.y, -1, 0), ink, options)

proc strokeEllipseSdf(artist: Artist2D; center, radii: Vec2;
                      thickness: float32; ink: chroma.Color;
                      options: DrawOptions) =
  if not (radii.x > 0 and radii.y > 0) or not (thickness > 0): return
  let reach = thickness * 0.5'f32
  artist.emitSdfQuad(
    ellipseBounds(center, radii).outset(reach + artist.aaMargin()),
    center, vec4(radii.x, radii.y, -1, reach), ink, options)

proc shadowRoundedRectSdf(artist: Artist2D; area: bumpy.Rect; radius: float32;
                          blur: float32; ink: chroma.Color;
                          options: DrawOptions) =
  ## quad reaches 3 blur radii past the (already offset) rect,
  ## where the falloff has faded out.
  if not (area.w > 0 and area.h > 0): return
  let softness = max(blur, 0'f32)
  let half = area.wh * 0.5'f32
  artist.emitSdfQuad(area.outset(softness * 3 + artist.aaMargin()),
    area.xy + half,
    vec4(half.x, half.y, area.clampedRadius(radius), -softness), ink, options)

