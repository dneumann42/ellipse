proc configureScaling*(artist: Artist2D; logicalSize: Vec2; mode = Fit) =
  artist.requireIdle()
  discard scalingTransform(logicalSize, vec2(1, 1), mode)
  artist.logicalSize = logicalSize
  artist.scaling = mode

proc windowTransform*(artist: Artist2D): ScalingTransform =
  var width, height: cint
  if artist.window == nil: raise newException(SDLError, "Artist has no window")
  if not getWindowSizeInPixels(artist.window, width, height): failSDL("Get drawable size")
  scalingTransform(artist.logicalSize, vec2(float32(width), float32(height)), artist.scaling)

proc windowSize*(artist: Artist2D): Vec2 =
  ## window points, not drawable pixels. the GUI viewport follows this,
  ## so game scaling never letterboxes/crops it.
  var width, height: cint
  if artist.window == nil: raise newException(SDLError, "Artist has no window")
  if not getWindowSize(artist.window, width, height): failSDL("Get window size")
  result = vec2(float32(width), float32(height))

proc drawableSize*(artist: Artist2D): Vec2 =
  var width, height: cint
  if artist.window == nil: raise newException(SDLError, "Artist has no window")
  if not getWindowSizeInPixels(artist.window, width, height):
    failSDL("Get drawable size")
  result = vec2(float32(width), float32(height))

proc windowToLogical*(artist: Artist2D; point: Vec2): Vec2 =
  var width, height, pixelWidth, pixelHeight: cint
  if artist.window == nil: raise newException(SDLError, "Artist has no window")
  if not getWindowSize(artist.window, width, height) or
      not getWindowSizeInPixels(artist.window, pixelWidth, pixelHeight):
    failSDL("Get window and drawable sizes")
  let drawable = vec2(float32(pixelWidth), float32(pixelHeight))
  let transform = scalingTransform(artist.logicalSize, drawable, artist.scaling)
  transform.windowToLogical(point, vec2(float32(width), float32(height)), drawable)

func lastFrameStats*(artist: Artist2D): FrameStats = artist.frameStats

func hasDrawWork*(artist: Artist2D): bool =
  artist.passes.len > 1 or artist.indices.len > 0

proc beginFrame*(artist: Artist2D; clear = black2D) =
  artist.requireIdle()
  artist.curveScale = vec2(1, 1)
  if artist.window != nil:
    var width, height: cint
    if getWindowSizeInPixels(artist.window, width, height) and width > 0 and height > 0:
      artist.curveScale = scalingTransform(artist.logicalSize,
        vec2(float32(width), float32(height)), artist.scaling).scale
  artist.clip = none(bumpy.Rect)
  artist.recording = true
  artist.passes.add TargetPass(clear: some(clear))

func drawClip*(artist: Artist2D): Option[bumpy.Rect] = artist.clip

proc setDrawClip*(artist: Artist2D; bounds: Option[bumpy.Rect]) =
  ## clip is in the active target's logical coords, not device pixels.
  artist.requireFrame()
  if bounds.isSome:
    let area = bounds.get
    if classify(area.x) in {fcNan, fcInf, fcNegInf} or
       classify(area.y) in {fcNan, fcInf, fcNegInf} or
       classify(area.w) in {fcNan, fcInf, fcNegInf} or
       classify(area.h) in {fcNan, fcInf, fcNegInf} or area.w < 0 or area.h < 0:
      raise newException(SDLError, "Expected a finite, nonnegative drawing clip")
  artist.clip = bounds

proc setTarget*(artist: Artist2D; canvas: Canvas; clear = none(chroma.Color);
                logicalSize = none(Vec2); scaling = none(ScalingMode);
                origin = vec2(0, 0)) =
  ## per-pass logical size/scaling, overriding the artist's (HUD over a
  ## letterboxed game pass, e.g.). canvas passes default to Stretch.
  artist.requireFrame()
  if canvas != nil and not artist.owned(canvas.texture):
    raise newException(SDLError, "Invalid or foreign canvas")
  if canvas == nil and artist.window == nil:
    raise newException(SDLError, "Artist has no window")
  if clear.isNone and artist.passes[^1].target == canvas and
      artist.passes[^1].logical == logicalSize and
      artist.passes[^1].scaling == scaling and artist.passes[^1].origin == origin and
      artist.passes[^1].windowPixels.isNone: return
  artist.passes.add TargetPass(target: canvas, first: artist.batches.len, clear: clear,
    logical: logicalSize, scaling: scaling, origin: origin)

proc setWindowPixelTarget*(artist: Artist2D; pixels: Vec2; scale: float32;
                           clear: Option[chroma.Color]) =
  ## Retain the recorded pixel mapping even if acquire returns a new extent.
  artist.requireFrame()
  artist.passes.add TargetPass(first: artist.batches.len, clear: clear,
    windowPixels: some(pixels), deviceScale: scale)

proc popTarget*(artist: Artist2D) =
  ## Re-selects the pass that was current before the most recent
  ## setTarget/setWindowPixelTarget, replicating its target and
  ## transform exactly (no clear). Lets a painter render into a
  ## scratch canvas mid-frame (setTarget scratch, draw, popTarget)
  ## and keep recording into the caller's pass - passes play in
  ## order, so the scratch pass completes before the resumed pass
  ## samples it. No-op with fewer than two passes.
  artist.requireFrame()
  if artist.passes.len < 2:
    return
  let previous = artist.passes[^2]
  if previous.windowPixels.isSome:
    artist.setWindowPixelTarget(previous.windowPixels.get,
                                previous.deviceScale, none(chroma.Color))
  else:
    artist.setTarget(previous.target, none(chroma.Color), previous.logical,
                     previous.scaling, origin = previous.origin)

proc beginCanvasFrame*(artist: Artist2D; canvas: Canvas; clear: chroma.Color;
                       logicalSize, origin: Vec2) =
  artist.beginFrame(clear)
  try:
    artist.setTarget(canvas, some(clear), some(logicalSize), origin = origin)
    artist.passes.delete(0)
  except CatchableError:
    artist.passes.setLen(0)
    artist.recording = false
    raise

proc pixelScale*(artist: Artist2D): float32 =
  artist.requireFrame()
  let pass = artist.passes[^1]
  if pass.windowPixels.isSome: return pass.deviceScale
  if pass.target == nil:
    if pass.logical.isSome and artist.window != nil:
      var width, height: cint
      if getWindowSizeInPixels(artist.window, width, height) and width > 0 and height > 0:
        let transform = scalingTransform(pass.logical.get,
          vec2(float32(width), float32(height)), pass.scaling.get(artist.scaling))
        return max(transform.scale.x, transform.scale.y)
    return max(artist.curveScale.x, artist.curveScale.y)
  if pass.logical.isNone: return 1
  let size = pass.target.texture.size
  let logical = pass.logical.get
  if logical.x <= 0 or logical.y <= 0: return 1
  min(size.x / logical.x, size.y / logical.y)

proc passTransform(artist: Artist2D; pass: TargetPass; size: Vec2): ScalingTransform =
  if pass.windowPixels.isSome:
    let visible = min(size, pass.windowPixels.get)
    return ScalingTransform(scale: vec2(pass.deviceScale, pass.deviceScale),
      viewport: bumpy.rect(0, 0, visible.x, visible.y))
  if pass.target == nil:
    if pass.logical.isSome or pass.scaling.isSome:
      scalingTransform(pass.logical.get(artist.logicalSize), size,
                       pass.scaling.get(artist.scaling))
    else:
      scalingTransform(artist.logicalSize, size, artist.scaling)
  elif pass.scaling.isSome:
    scalingTransform(pass.logical.get(size), size, pass.scaling.get)
  else:
    scalingTransform(pass.logical.get(size), size, Stretch)

proc currentPixelTransform(artist: Artist2D): ScalingTransform =
  artist.requireFrame()
  let pass = artist.passes[^1]
  let size =
    if pass.target == nil:
      if artist.window == nil: return ScalingTransform(scale: vec2(1, 1))
      var width, height: cint
      if not getWindowSizeInPixels(artist.window, width, height) or
          width <= 0 or height <= 0: return ScalingTransform(scale: vec2(1, 1))
      vec2(float32(width), float32(height))
    else:
      pass.target.texture.size
  result = artist.passTransform(pass, size)
  result.offset -= pass.origin * result.scale

proc logicalPixelSize*(artist: Artist2D): Vec2 =
  ## Logical units per device pixel, per axis.
  let scale = artist.currentPixelTransform().scale
  vec2(if scale.x > 0: 1 / scale.x else: 1'f32,
       if scale.y > 0: 1 / scale.y else: 1'f32)

proc cancelFrame*(artist: Artist2D) =
  artist.requireFrame()
  artist.recording = false
  artist.vertices.setLen(0)
  artist.indices.setLen(0)
  artist.batches.setLen(0)
  artist.passes.setLen(0)

proc startBatch(artist: Artist2D; texture: Texture2D; options: DrawOptions;
                count: int; blend = true) =
  artist.requireFrame()
  if not artist.owned(texture):
    raise newException(SDLError, "Invalid or foreign texture")
  let target = artist.passes[^1].target
  if target != nil and target.texture == texture:
    raise newException(SDLError, "Cannot sample the active canvas")
  if target == nil and artist.window == nil:
    raise newException(SDLError, "Select a canvas before drawing with a headless artist")
  var shader = if options.shader == nil: artist.builtin else: options.shader
  var usePalette = false
  if artist.paletteTexture != nil and
      (shader == artist.builtin or shader == artist.builtinSdf):
    shader = artist.paletteVariant(shader)
    usePalette = true
  if shader.fragment == nil or shader.owner != cast[pointer](artist):
    raise newException(SDLError, "Invalid or foreign shader")
  let filter = options.filter.get(texture.filter)
  if artist.batches.len > artist.passes[^1].first:
    template last: untyped = artist.batches[^1]
    if last.shader == shader and last.texture == texture and last.filter == filter and
        last.clip == artist.clip and last.blend == blend and
        (not shader.params or last.params == options.params):
      last.count += uint32(count)
      return
  let format = if target == nil: artist.windowFormat else: target.texture.format
  let pipeline = artist.pipelineFor(shader, format, blend)
  artist.batches.add Batch(clip: artist.clip, texture: texture, pipeline: pipeline, shader: shader,
    filter: filter, blend: blend, usesParams: shader.params, palette: usePalette,
    params: options.params,
    first: uint32(artist.indices.len), count: uint32(count))

func grownBufferSize(required, capacity: uint32): uint32 =
  let doubled = min(high(uint32).uint64, capacity.uint64 * 2)
  uint32(max(required.uint64, max(65536'u64, doubled)))

proc ensureBuffer(artist: Artist2D; buffer: var GPUBuffer; capacity: var uint32;
                  bytes: uint32; usage: uint32) =
  if bytes <= capacity: return
  var info = GPUBufferCreateInfo(size: grownBufferSize(bytes, capacity), usage: usage)
  let replacement = createGPUBuffer(artist.device, addr info)
  if replacement == nil: failSDL("Grow 2D geometry buffer")
  if buffer != nil: releaseGPUBuffer(artist.device, buffer)
  buffer = replacement
  capacity = info.size

proc uploadGeometry(artist: Artist2D; command: GPUCommandBuffer) =
  let vertexBytes = artist.vertices.len.uint64 * sizeof(Vertex2D).uint64
  let indexBytes = artist.indices.len.uint64 * sizeof(uint32).uint64
  let total = vertexBytes + indexBytes
  if total > high(uint32).uint64:
    raise newException(SDLError, "2D geometry exceeds SDL buffer size")
  if total > artist.transferCapacity.uint64:
    var info = GPUTransferBufferCreateInfo(size: grownBufferSize(uint32(total), artist.transferCapacity))
    let replacement = createGPUTransferBuffer(artist.device, addr info)
    if replacement == nil: failSDL("Grow 2D transfer buffer")
    if artist.transfer != nil: releaseGPUTransferBuffer(artist.device, artist.transfer)
    artist.transfer = replacement
    artist.transferCapacity = info.size
  artist.ensureBuffer(artist.vertexBuffer, artist.vertexCapacity, uint32(vertexBytes),
    uint32(GPU_BUFFERUSAGE_VERTEX))
  artist.ensureBuffer(artist.indexBuffer, artist.indexCapacity, uint32(indexBytes),
    uint32(GPU_BUFFERUSAGE_INDEX))
  let mapped = cast[ptr UncheckedArray[byte]](mapGPUTransferBuffer(artist.device, artist.transfer, true))
  if mapped == nil: failSDL("Map 2D geometry")
  copyMem(addr mapped[0], addr artist.vertices[0], int(vertexBytes))
  copyMem(addr mapped[int(vertexBytes)], addr artist.indices[0], int(indexBytes))
  unmapGPUTransferBuffer(artist.device, artist.transfer)
  let pass = beginGPUCopyPass(command)
  var source = GPUTransferBufferLocation(transfer_buffer: cast[ptr GPUTransferBuffer](artist.transfer))
  var destination = GPUBufferRegion(buffer: cast[ptr GPUBuffer](artist.vertexBuffer),
    size: uint32(vertexBytes))
  uploadToGPUBuffer(pass, addr source, addr destination, true)
  source.offset = uint32(vertexBytes)
  destination = GPUBufferRegion(buffer: cast[ptr GPUBuffer](artist.indexBuffer), size: uint32(indexBytes))
  uploadToGPUBuffer(pass, addr source, addr destination, true)
  endGPUCopyPass(pass)
  artist.frameStats.uploads = 1

proc playPass(artist: Artist2D; command: GPUCommandBuffer; index: int;
              windowTexture: GPUTexture; windowSize: Vec2) =
  let recorded = artist.passes[index]
  let canvas = recorded.target
  let texture = if canvas == nil: windowTexture else: canvas.texture.gpu
  if texture == nil: return
  let last = if index == artist.passes.high: artist.batches.len else: artist.passes[index + 1].first
  if last == recorded.first and recorded.clear.isNone: return
  if last == recorded.first and index < artist.passes.high and
      artist.passes[index + 1].target == canvas and
      artist.passes[index + 1].clear.isSome:
    return
  let clearColor = if recorded.clear.isSome and artist.paletteTexture != nil:
                       some(nearestPaletteColor(artist.paletteColors, recorded.clear.get))
                     else:
                       recorded.clear
  var target = colorTarget(texture, clearColor)
  let pass = beginGPURenderPass(command, addr target, 1, nil)
  defer: endGPURenderPass(pass)
  inc artist.frameStats.passes
  if last == recorded.first: return
  let size = if canvas == nil: windowSize else: canvas.size
  var transform = artist.passTransform(recorded, size)
  transform.offset -= recorded.origin * transform.scale
  let visible = transform.viewport
  proc scissor(logical: Option[bumpy.Rect]): sdl3.Rect =
    var left = visible.x
    var top = visible.y
    var right = left + visible.w
    var bottom = top + visible.h
    if logical.isSome:
      let area = logical.get
      let start = area.xy * transform.scale + transform.offset
      let stop = (area.xy + area.wh) * transform.scale + transform.offset
      left = max(left, start.x)
      top = max(top, start.y)
      right = min(right, stop.x)
      bottom = min(bottom, stop.y)
    if right <= left or bottom <= top: return
    sdl3.Rect(x: cint(round(left)), y: cint(round(top)),
      w: cint(round(right) - round(left)), h: cint(round(bottom) - round(top)))
  let clipScale = vec2(2, -2) / size
  var projection = vec4(transform.scale * clipScale,
    transform.offset * clipScale + vec2(-1, 1))
  pushGPUVertexUniformData(command, 0, addr projection, uint32(sizeof(projection)))
  var vertices = GPUBufferBinding(buffer: cast[ptr GPUBuffer](artist.vertexBuffer))
  var indices = GPUBufferBinding(buffer: cast[ptr GPUBuffer](artist.indexBuffer))
  bindGPUVertexBuffers(pass, 0, addr vertices, 1)
  bindGPUIndexBuffer(pass, addr indices, GPU_INDEXELEMENTSIZE_32BIT)
  var pipeline: GPUGraphicsPipeline
  var boundTexture: GPUTexture
  var boundSampler: ptr GPUSampler
  var boundPalette: GPUTexture
  var previousClip: Option[bumpy.Rect]
  var clip: sdl3.Rect
  for i in recorded.first ..< last:
    let batch = addr artist.batches[i]
    if i == recorded.first or batch.clip != previousClip:
      previousClip = batch.clip
      clip = scissor(batch.clip)
      if clip.w > 0 and clip.h > 0:
        setGPUScissor(pass, addr clip)
    if clip.w == 0 or clip.h == 0: continue
    let pipelineChanged = pipeline != batch.pipeline
    if pipelineChanged:
      pipeline = batch.pipeline
      boundPalette = nil
      bindGPUGraphicsPipeline(pass, pipeline)
    let sampler = artist.samplers[batch.filter]
    if pipelineChanged or boundTexture != batch.texture.gpu or boundSampler != sampler:
      boundTexture = batch.texture.gpu
      boundSampler = sampler
      var binding = GPUTextureSamplerBinding(texture: cast[ptr GPUTexture](boundTexture), sampler: sampler)
      bindGPUFragmentSamplers(pass, 0, addr binding, 1)
    if batch.palette and artist.paletteTexture != nil and
        boundPalette != artist.paletteTexture.gpu:
      boundPalette = artist.paletteTexture.gpu
      var paletteBinding = GPUTextureSamplerBinding(
        texture: cast[ptr GPUTexture](boundPalette), sampler: artist.samplers[Nearest])
      bindGPUFragmentSamplers(pass, 1, addr paletteBinding, 1)
    if batch.palette:
      let paletteInfo = vec4(float32(artist.paletteColors.len), 0, 0, 0)
      pushGPUFragmentUniformData(command, 0, addr paletteInfo, uint32(sizeof(paletteInfo)))
    elif batch.usesParams:
      pushGPUFragmentUniformData(command, 0, addr batch.params, uint32(sizeof(ShaderParams)))
    drawGPUIndexedPrimitives(pass, batch.count, 1, batch.first, 0, 0)
    inc artist.frameStats.draws

proc acquireSwapchainTexture(command: GPUCommandBuffer; window: Window;
                             texture: var GPUTexture; width, height: var uint32): bool
    {.cdecl, importc: "SDL_AcquireGPUSwapchainTexture", dynlib: sdl3.LibName.}

proc endFrame*(artist: Artist2D): bool {.discardable.} =
  artist.requireFrame()
  defer: artist.cancelFrame()
  artist.frameStats = default(FrameStats)
  result = true
  let frameStart = getMonoTime().ticks
  let command = artist.newCommand()
  var windowTexture: GPUTexture
  var width, height: uint32
  var submitted = false
  defer:
    if not submitted:
      if windowTexture == nil: discard cancelGPUCommandBuffer(command)
      else: discard submitGPUCommandBuffer(command)
  let acquireStart = getMonoTime().ticks
  var acquired = true
  var drawsWindow, expectsWindowPixels: bool
  for pass in artist.passes:
    drawsWindow = drawsWindow or pass.target == nil
    expectsWindowPixels = expectsWindowPixels or pass.windowPixels.isSome
  let windowVisible = drawsWindow and artist.window != nil and
    (getWindowFlags(artist.window) and (WINDOW_HIDDEN or WINDOW_MINIMIZED)) == 0
  if windowVisible:
    acquired = acquireSwapchainTexture(command, artist.window, windowTexture,
      width, height)
  artist.frameStats.acquireNs = getMonoTime().ticks - acquireStart
  if not acquired or (expectsWindowPixels and windowVisible and windowTexture == nil):
    artist.frameStats.endFrameNs = getMonoTime().ticks - frameStart
    return false
  let swapSize = vec2(float32(width), float32(height))
  if windowTexture != nil:
    for pass in artist.passes:
      if pass.windowPixels.isSome and pass.windowPixels.get != swapSize:
        artist.frameStats.windowExtentChanged = true
        break
  let uploadStart = getMonoTime().ticks
  if artist.indices.len > 0: artist.uploadGeometry(command)
  artist.frameStats.uploadNs = getMonoTime().ticks - uploadStart
  for index in 0 ..< artist.passes.len:
    artist.playPass(command, index, windowTexture, swapSize)
  artist.frameStats.swapW = width
  artist.frameStats.swapH = height
  submitted = true
  let submitStart = getMonoTime().ticks
  if not submitGPUCommandBuffer(command): failSDL("Submit 2D frame")
  artist.frameStats.submitNs = getMonoTime().ticks - submitStart
  artist.frameStats.endFrameNs = getMonoTime().ticks - frameStart
