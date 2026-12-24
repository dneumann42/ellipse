import std/[monotimes, tables, options]
import sdl3, chroma
import sdl3_image
import ../../sdlErrors
import ../scaling
export scaling, sdlErrors, options, chroma

include rendererState, shaderPipelines, gpuResources, paletteEnforcement, frameSubmission, shapeGeometry

proc draw*(artist: Artist2D; image: Sprite; destination: bumpy.Rect; options = DrawOptions()) =
  if image.texture == nil: raise newException(SDLError, "Expected a valid sprite")
  if not (destination.w > 0 and destination.h > 0): return
  artist.startBatch(image.texture, options, QuadIndices.len)
  let base = uint32(artist.vertices.len)
  let rotated = options.rotation != 0
  let transform = if rotated: pose(destination, options, false) else: default(Pose)
  let region = image.region
  let size = image.texture.size
  let halfTexel = vec2(0.5)
  let uvBounds = vec4((region.xy + halfTexel) / size,
    (region.xy + region.wh - halfTexel) / size)
  let tint = premultiply(options.tint.get(White2D))
  for corner in [vec2(0, 0), vec2(1, 0), vec2(1, 1), vec2(0, 1)]:
    let u = if options.flipX: 1 - corner.x else: corner.x
    let v = if options.flipY: 1 - corner.y else: corner.y
    let position = destination.xy + destination.wh * corner
    artist.vertices.add Vertex2D(
      position: (if rotated: transform.apply(position) else: position),
      uv: (region.xy + vec2(u, v) * region.wh) / size,
      color: tint, bounds: uvBounds)
  for index in QuadIndices: artist.indices.add base + index

proc draw*(artist: Artist2D; image: Sprite; position: Vec2; options = DrawOptions()) =
  artist.draw(image, rect(position, image.region.wh), options)

proc draw*(artist: Artist2D; image: Texture2D; destination: bumpy.Rect; options = DrawOptions()) =
  if image == nil: raise newException(SDLError, "Expected a texture")
  let size = image.size
  artist.draw(image.sprite(rect(vec2(), size)), destination, options)

proc draw*(artist: Artist2D; image: Texture2D; position: Vec2; options = DrawOptions()) =
  if image == nil: raise newException(SDLError, "Expected a texture")
  let size = image.size
  artist.draw(image, rect(position, size), options)

proc draw*(artist: Artist2D; canvas: Canvas; destination: bumpy.Rect; options = DrawOptions()) =
  if canvas == nil: raise newException(SDLError, "Expected a canvas")
  artist.draw(canvas.texture, destination, options)

proc draw*(artist: Artist2D; canvas: Canvas; position: Vec2; options = DrawOptions()) =
  if canvas == nil: raise newException(SDLError, "Expected a canvas")
  artist.draw(canvas.texture, position, options)

proc drawPixelTexture*(artist: Artist2D; texture: Texture2D; extent: Vec2;
                       bounds: bumpy.Rect) =
  ## Snap both viewport edges in device space and crop the source to that
  ## footprint. The source and destination have exactly the same pixel extent.
  let transform = artist.currentPixelTransform()
  let topLeft = transform.toDrawable(bounds.xy)
  let bottomRight = transform.toDrawable(bounds.xy + bounds.wh)
  let start = vec2(round(topLeft.x), round(topLeft.y))
  let stop = vec2(round(bottomRight.x), round(bottomRight.y))
  let footprint = min(extent, stop - start)
  if footprint.x < 1 or footprint.y < 1: return
  let origin = transform.toLogical(start)
  artist.draw(texture.sprite(rect(vec2(0, 0), footprint)),
    rect(origin, footprint / transform.scale), DrawOptions(filter: some(Nearest)))

proc presentPixelCanvas*(artist: Artist2D; canvas: Canvas; pixels: Vec2;
                         scale: float32; background: chroma.Color) =
  # alpha < 1 (transparent windows): clear to transparent black so
  # undrawn pixels present alpha 0 instead of undefined contents
  let clear = if background.a >= 1: some(background)
              else: some(Transparent2D)
  artist.setWindowPixelTarget(pixels, scale, clear)
  let footprint = min(canvas.size, pixels)
  artist.draw(canvas.texture.sprite(bumpy.rect(0, 0, footprint.x, footprint.y)),
    bumpy.rect(0, 0, footprint.x / scale, footprint.y / scale),
    DrawOptions(filter: some(Nearest)))

proc drawMesh*(artist: Artist2D; vertices: openArray[Vertex2D]; indices: openArray[uint32];
               texture: Texture2D = nil; options = DrawOptions()) =
  artist.requireFrame()
  if indices.len == 0: return
  if indices.len mod 3 != 0: raise newException(ValueError, "Expected triangle indices")
  for index in indices:
    if index.uint64 >= vertices.len.uint64: raise newException(ValueError, "Invalid mesh index")
  var minimum = vertices[0].position
  var maximum = minimum
  for vertex in vertices:
    minimum = min(minimum, vertex.position)
    maximum = max(maximum, vertex.position)
  let extent = maximum - minimum
  let transform = pose(rect(minimum, extent), options, true)
  artist.startBatch((if texture == nil: artist.white else: texture), options, indices.len)
  let base = uint32(artist.vertices.len)
  let tint = options.tint.get(White2D)
  for vertex in vertices:
    artist.vertices.add Vertex2D(position: transform.apply(vertex.position),
      uv: vertex.uv, color: premultiply(modulate(vertex.color, tint)), bounds: vec4(0, 0, 1, 1))
  for index in indices: artist.indices.add base + index

proc fillRect*(artist: Artist2D; rect: bumpy.Rect; color: chroma.Color; options = DrawOptions()) =
  if not (rect.w > 0 and rect.h > 0): return
  if artist.sdfEligible(options):
    artist.fillRoundedRectSdf(rect, 0, color, options)
  else:
    artist.emitShape(rect.corners, QuadIndices, rect, color, options)

proc replaceRect*(artist: Artist2D; area: bumpy.Rect; color: chroma.Color) =
  ## Write the background into a retained target, including its alpha.
  if area.w > 0 and area.h > 0:
    artist.emitShape(area.corners, QuadIndices, area, color, DrawOptions(), blend = false)

proc fillConvexAa(artist: Artist2D; points: openArray[Vec2]; color: chroma.Color;
                    options: DrawOptions): bool =
  ## Convex polygon fill with an analytic coverage ramp: the polygon is
  ## emitted once at full alpha plus an outward band (one device pixel)
  ## fading to transparent, so edges land on partially covered pixels
  ## instead of staircase jaggies. Concave/degenerate input returns
  ## false and the caller falls back to the plain triangulated fill.
  if options.shader != nil or options.rotation != 0 or options.flipX or
      options.flipY:
    return false
  let n = points.len
  if n < 3:
    return false
  var centroid = vec2(0, 0)
  for point in points:
    centroid += point
  centroid = centroid * (1 / float32(n))
  var turnSign = 0'f32
  var area2 = 0'f32
  for i in 0 ..< n:
    let a = points[i]
    let b = points[(i + 1) mod n]
    let c = points[(i + 2) mod n]
    area2 += cross(a, b)
    let turn = cross(b - a, c - b)
    if turn != 0:
      if turnSign == 0:
        turnSign = turn
      elif (turn > 0) != (turnSign > 0):
        return false
  if area2 == 0:
    return false
  let indices = triangulatePolygon(points)
  if indices.len == 0:
    return false
  let pixel = artist.logicalPixelSize()
  let band = max(pixel.x, pixel.y)
  var normals: seq[Vec2]
  normals.setLen(n)
  for i in 0 ..< n:
    let a = points[i]
    let b = points[(i + 1) mod n]
    let delta = b - a
    let length = delta.length
    if length <= 0:
      return false
    let dir = delta / length
    var normal = vec2(-dir.y, dir.x)
    if dot(normal, (a + b) * 0.5'f32 - centroid) < 0:
      normal = normal * -1'f32
    normals[i] = normal
  var outer: seq[Vec2]
  outer.setLen(n)
  for i in 0 ..< n:
    let bisector = normals[(i + n - 1) mod n] + normals[i]
    let bisectorLen = bisector.length
    if bisectorLen < 1e-6:
      outer[i] = points[i] + normals[i] * band
    else:
      let miter = bisector / bisectorLen
      let scale = min(band / max(dot(miter, normals[i]), 0.25'f32), band * 4)
      outer[i] = points[i] + miter * scale
  let tint = shapeColor(color, options)
  artist.startBatch(artist.white, options, indices.len + n * 6)
  let base = uint32(artist.vertices.len)
  for point in points:
    artist.solid(point, tint)
  for point in outer:
    artist.solid(point, Transparent2D)
  for index in indices:
    artist.indices.add base + index
  let orient = if area2 > 0: 1'f32 else: -1'f32
  for i in 0 ..< n:
    let j = (i + 1) mod n
    let a = base + uint32(i)
    let b = base + uint32(j)
    let oa = base + uint32(n + i)
    let ob = base + uint32(n + j)
    if cross(points[j] - points[i], outer[j] - points[i]) * orient >= 0:
      artist.indices.add [a, b, ob, a, ob, oa]
    else:
      artist.indices.add [b, a, oa, b, oa, ob]
  true

proc fillTriangle*(artist: Artist2D; a, b, c: Vec2; color: chroma.Color; options = DrawOptions()) =
  let points = [a, b, c]
  if artist.fillConvexAa(points, color, options):
    return
  artist.emitShape(points, [0'u32, 1, 2], pointBounds(points), color, options)

proc drawLine*(artist: Artist2D; edge: Segment; color: chroma.Color; thickness = 1'f32;
               options = DrawOptions()) =
  artist.strokePath([edge.at, edge.to], false, thickness, color, options)

proc drawPolyline*(artist: Artist2D; points: openArray[Vec2]; color: chroma.Color;
                   thickness = 1'f32; options = DrawOptions()) =
  artist.strokePath(points, false, thickness, color, options)

proc strokePolygon*(artist: Artist2D; points: Polygon; color: chroma.Color;
                    thickness = 1'f32; options = DrawOptions()) =
  artist.strokePath(points, true, thickness, color, options)

proc strokeRect*(artist: Artist2D; rect: bumpy.Rect; color: chroma.Color; thickness = 1'f32;
                 options = DrawOptions()) =
  if not (rect.w > 0 and rect.h > 0): return
  if artist.sdfEligible(options):
    artist.strokeRoundedRectSdf(rect, 0, thickness, color, options)
  else:
    artist.strokePath(rect.corners, true, thickness, color, options)

proc strokeTriangle*(artist: Artist2D; a, b, c: Vec2; color: chroma.Color;
                     thickness = 1'f32; options = DrawOptions()) =
  artist.strokePath([a, b, c], true, thickness, color, options)

proc fillPolygon*(artist: Artist2D; points: Polygon; color: chroma.Color;
                  options = DrawOptions()) =
  artist.requireFrame()
  if artist.fillConvexAa(points, color, options):
    return
  let indices = triangulatePolygon(points)
  if indices.len > 0:
    artist.emitShape(points, indices, pointBounds(points), color, options)

proc fillEllipse*(artist: Artist2D; center, radius: Vec2; color: chroma.Color;
                  options = DrawOptions()) =
  artist.requireFrame()
  if not (radius.x > 0 and radius.y > 0): return
  if artist.sdfEligible(options):
    artist.fillEllipseSdf(center, radius, color, options)
    return
  artist.ellipsePath(center, radius, 0, float32(TAU), true)
  artist.convexFan(artist.path, ellipseBounds(center, radius), color, options)

proc strokeEllipse*(artist: Artist2D; center, radius: Vec2; color: chroma.Color;
                    thickness = 1'f32; options = DrawOptions()) =
  artist.requireFrame()
  if not (radius.x > 0 and radius.y > 0): return
  if artist.sdfEligible(options):
    artist.strokeEllipseSdf(center, radius, thickness, color, options)
    return
  artist.ellipsePath(center, radius, 0, float32(TAU), true)
  artist.strokePath(artist.path, true, thickness, color, options)

proc fillCircle*(artist: Artist2D; shape: Circle; color: chroma.Color;
                 options = DrawOptions()) =
  artist.fillEllipse(shape.pos, vec2(shape.radius), color, options)

proc strokeCircle*(artist: Artist2D; shape: Circle; color: chroma.Color;
                   thickness = 1'f32; options = DrawOptions()) =
  artist.strokeEllipse(shape.pos, vec2(shape.radius), color, thickness, options)

proc fillArc*(artist: Artist2D; shape: Circle; start, sweep: float32;
              color: chroma.Color; options = DrawOptions()) =
  artist.requireFrame()
  if not (shape.radius > 0 and abs(sweep) > 0): return
  if abs(sweep) >= float32(TAU):
    artist.fillCircle(shape, color, options)
    return
  artist.ellipsePath(shape.pos, vec2(shape.radius), start, sweep, false, true)
  artist.convexFan(artist.path, ellipseBounds(shape.pos, vec2(shape.radius)), color, options)

proc strokeArc*(artist: Artist2D; shape: Circle; start, sweep: float32;
                color: chroma.Color; thickness = 1'f32; options = DrawOptions()) =
  artist.requireFrame()
  if not (shape.radius > 0 and abs(sweep) > 0): return
  if abs(sweep) >= float32(TAU):
    artist.strokeCircle(shape, color, thickness, options)
    return
  artist.ellipsePath(shape.pos, vec2(shape.radius), start, sweep, false)
  artist.strokePath(artist.path, false, thickness, color, options)

proc fillRoundedRect*(artist: Artist2D; rect: bumpy.Rect; radius: float32;
                      color: chroma.Color; options = DrawOptions()) =
  artist.requireFrame()
  if not (rect.w > 0 and rect.h > 0): return
  if artist.sdfEligible(options):
    artist.fillRoundedRectSdf(rect, radius, color, options)
  elif radius <= 0: artist.fillRect(rect, color, options)
  else:
    artist.roundedPath(rect, radius)
    artist.convexFan(artist.path, rect, color, options)

proc strokeRoundedRect*(artist: Artist2D; rect: bumpy.Rect; radius: float32;
                        color: chroma.Color; thickness = 1'f32; options = DrawOptions()) =
  artist.requireFrame()
  if not (rect.w > 0 and rect.h > 0): return
  if artist.sdfEligible(options):
    artist.strokeRoundedRectSdf(rect, radius, thickness, color, options)
  elif radius <= 0: artist.strokeRect(rect, color, thickness, options)
  else:
    artist.roundedPath(rect, radius)
    artist.strokePath(artist.path, true, thickness, color, options)

proc fillRoundedRectShadow*(artist: Artist2D; rect: bumpy.Rect; radius: float32;
                            blur: float32; color: chroma.Color;
                            offset = vec2(0'f32, 0'f32);
                            options = DrawOptions()) =
  ## draw before the panel it shadows; colour carries the alpha.
  ## rotated/custom-shader draws can't do the falloff, hard silhouette instead.
  artist.requireFrame()
  if not (rect.w > 0 and rect.h > 0): return
  let shifted = rect(rect.x + offset.x, rect.y + offset.y, rect.w, rect.h)
  if artist.sdfEligible(options):
    artist.shadowRoundedRectSdf(shifted, radius, blur, color, options)
  else:
    artist.fillRoundedRect(shifted, radius, color, options)
