proc configureScaling*(artist: Artist2D; logicalSize: Vec2; mode = fillCrop) =
  artist.requireIdle()
  discard scalingTransform(logicalSize, vec2(1, 1), mode)
  artist.logicalSize = logicalSize
  artist.scaling = mode

proc windowTransform*(artist: Artist2D): ScalingTransform =
  var width, height: cint
  if artist.window == nil: raise newException(SDLError, "Artist has no window")
  if not getWindowSizeInPixels(artist.window, width, height): failSDL("Get drawable size")
  scalingTransform(artist.logicalSize, vec2(float32(width), float32(height)), artist.scaling)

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

proc beginFrame*(artist: Artist2D; clear = black2D) =
  artist.requireIdle()
  artist.curveScale = vec2(1, 1)
  if artist.window != nil:
    var width, height: cint
    if getWindowSizeInPixels(artist.window, width, height) and width > 0 and height > 0:
      artist.curveScale = scalingTransform(artist.logicalSize,
        vec2(float32(width), float32(height)), artist.scaling).scale
  artist.recording = true
  artist.passes.add TargetPass(clear: some(clear))

proc setTarget*(artist: Artist2D; canvas: Canvas; clear = none(chroma.Color)) =
  artist.requireFrame()
  if canvas != nil and not artist.owned(canvas.texture):
    raise newException(SDLError, "Invalid or foreign canvas")
  if canvas == nil and artist.window == nil:
    raise newException(SDLError, "Artist has no window")
  if clear.isNone and artist.passes[^1].target == canvas: return
  artist.passes.add TargetPass(target: canvas, first: artist.batches.len, clear: clear)

proc cancelFrame*(artist: Artist2D) =
  artist.requireFrame()
  artist.recording = false
  artist.vertices.setLen(0)
  artist.indices.setLen(0)
  artist.batches.setLen(0)
  artist.passes.setLen(0)

proc startBatch(artist: Artist2D; texture: Texture2D; options: DrawOptions; count: int) =
  artist.requireFrame()
  if not artist.owned(texture):
    raise newException(SDLError, "Invalid or foreign texture")
  let target = artist.passes[^1].target
  if target != nil and target.texture == texture:
    raise newException(SDLError, "Cannot sample the active canvas")
  if target == nil and artist.window == nil:
    raise newException(SDLError, "Select a canvas before drawing with a headless artist")
  let shader = if options.shader == nil: artist.builtin else: options.shader
  if shader.fragment == nil or shader.owner != cast[pointer](artist):
    raise newException(SDLError, "Invalid or foreign shader")
  let filter = options.filter.get(texture.filter)
  if artist.batches.len > artist.passes[^1].first:
    template last: untyped = artist.batches[^1]
    if last.shader == shader and last.texture == texture and last.filter == filter and
        (not shader.params or last.params == options.params):
      last.count += uint32(count)
      return
  let pipeline = artist.pipelineFor(shader, if target == nil: artist.windowFormat else: canvasFormat)
  artist.batches.add Batch(texture: texture, pipeline: pipeline, shader: shader,
    filter: filter, usesParams: shader.params, params: options.params,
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
  var target = colorTarget(texture, recorded.clear)
  let pass = beginGPURenderPass(command, addr target, 1, nil)
  defer: endGPURenderPass(pass)
  inc artist.frameStats.passes
  if last == recorded.first: return
  let size = if canvas == nil: windowSize else: canvas.size
  let transform = if canvas == nil: scalingTransform(artist.logicalSize, size, artist.scaling)
                  else: scalingTransform(size, size, stretch)
  let visible = transform.viewport
  let left = round(visible.x)
  let top = round(visible.y)
  var clip = sdl3.Rect(x: cint(left), y: cint(top),
    w: cint(round(visible.x + visible.w) - left),
    h: cint(round(visible.y + visible.h) - top))
  if clip.w == 0 or clip.h == 0: return
  setGPUScissor(pass, addr clip)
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
  for i in recorded.first ..< last:
    let batch = addr artist.batches[i]
    let pipelineChanged = pipeline != batch.pipeline
    if pipelineChanged:
      pipeline = batch.pipeline
      bindGPUGraphicsPipeline(pass, pipeline)
    let sampler = artist.samplers[batch.filter]
    if pipelineChanged or boundTexture != batch.texture.gpu or boundSampler != sampler:
      boundTexture = batch.texture.gpu
      boundSampler = sampler
      var binding = GPUTextureSamplerBinding(texture: cast[ptr GPUTexture](boundTexture), sampler: sampler)
      bindGPUFragmentSamplers(pass, 0, addr binding, 1)
    if batch.usesParams:
      pushGPUFragmentUniformData(command, 0, addr batch.params, uint32(sizeof(ShaderParams)))
    drawGPUIndexedPrimitives(pass, batch.count, 1, batch.first, 0, 0)
    inc artist.frameStats.draws

proc endFrame*(artist: Artist2D) =
  artist.requireFrame()
  defer: artist.cancelFrame()
  artist.frameStats = default(FrameStats)
  let command = artist.newCommand()
  var windowTexture: GPUTexture
  var width, height: uint32
  var submitted = false
  defer:
    if not submitted:
      if windowTexture == nil: discard cancelGPUCommandBuffer(command)
      else: discard submitGPUCommandBuffer(command)
  if artist.indices.len > 0: artist.uploadGeometry(command)
  if artist.window != nil and
      (getWindowFlags(artist.window) and (WINDOW_HIDDEN or WINDOW_MINIMIZED)) == 0:
    if not waitAndAcquireGPUSwapchainTexture(command, artist.window, windowTexture, width, height):
      failSDL("Acquire 2D swapchain")
  for index in 0 ..< artist.passes.len:
    artist.playPass(command, index, windowTexture, vec2(float32(width), float32(height)))
  submitted = true
  if not submitGPUCommandBuffer(command): failSDL("Submit 2D frame")
