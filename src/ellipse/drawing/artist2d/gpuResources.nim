proc makeSampler(device: GPUDevice; info: ptr GPUSamplerCreateInfo): ptr GPUSampler
  {.cdecl, importc: "SDL_CreateGPUSampler", dynlib: sdl3.LibName.}
proc freeSampler(device: GPUDevice; sampler: ptr GPUSampler)
  {.cdecl, importc: "SDL_ReleaseGPUSampler", dynlib: sdl3.LibName.}

func size*(texture: Texture2D): Vec2 = vec2(float32(texture.width), float32(texture.height))
func size*(canvas: Canvas): Vec2 = canvas.texture.size
func filter*(canvas: Canvas): FilterMode = canvas.texture.filter
proc `filter=`*(canvas: Canvas; mode: FilterMode) = canvas.texture.filter = mode
func texture*(sprite: Sprite): Texture2D = sprite.texture
func region*(sprite: Sprite): bumpy.Rect = sprite.region

func owned(artist: Artist2D; texture: Texture2D): bool =
  texture != nil and texture.gpu != nil and texture.owner == cast[pointer](artist)

proc allocateTexture(artist: Artist2D; width, height: int; filter: FilterMode;
                     target: bool): Texture2D =
  if width <= 0 or height <= 0 or width.uint64 > high(uint32).uint64 or
      height.uint64 > high(uint32).uint64:
    raise newException(SDLError, "Invalid 2D texture dimensions")
  let usage = GPU_TEXTUREUSAGE_SAMPLER or
    (if target: GPU_TEXTUREUSAGE_COLOR_TARGET else: 0'u)
  var info = GPUTextureCreateInfo(format: canvasFormat, usage: GPUTextureUsageFlags(usage),
    width: uint32(width), height: uint32(height), layer_count_or_depth: 1, num_levels: 1)
  let gpu = createGPUTexture(artist.device, addr info)
  if gpu == nil: failSDL("Create 2D texture")
  result = Texture2D(gpu: gpu, owner: cast[pointer](artist), width: width, height: height, filter: filter)
  artist.textures[cast[pointer](result)] = result

proc releaseTexture(artist: Artist2D; texture: Texture2D) =
  releaseGPUTexture(artist.device, texture.gpu)
  texture.gpu = nil

proc destroyTexture*(artist: Artist2D; texture: Texture2D) =
  artist.requireIdle()
  if not artist.owned(texture):
    raise newException(SDLError, "Invalid or foreign texture")
  artist.releaseTexture(texture)
  artist.textures.del(cast[pointer](texture))

proc newCommand(artist: Artist2D): GPUCommandBuffer =
  result = acquireGPUCommandBuffer(artist.device)
  if result == nil: failSDL("Acquire 2D command buffer")

proc createTexture*(artist: Artist2D; width, height: int; pixels: openArray[ColorRGBA];
                    filter = linear): Texture2D =
  artist.requireIdle()
  if width <= 0 or height <= 0 or width > int(high(int32)) div 4 or
      height > int(high(int32)) div (width * 4) or pixels.len != width * height:
    raise newException(SDLError, "Expected tightly packed RGBA8 pixels")
  var info = GPUTransferBufferCreateInfo(size: uint32(pixels.len * sizeof(ColorRGBA)))
  let staging = createGPUTransferBuffer(artist.device, addr info)
  if staging == nil: failSDL("Create texture staging buffer")
  defer: releaseGPUTransferBuffer(artist.device, staging)
  let mapped = cast[ptr UncheckedArray[ColorRGBX]](mapGPUTransferBuffer(artist.device, staging, false))
  if mapped == nil: failSDL("Map texture staging buffer")
  for i, pixel in pixels: mapped[i] = pixel.rgbx
  unmapGPUTransferBuffer(artist.device, staging)

  result = artist.allocateTexture(width, height, filter, false)
  try:
    let command = artist.newCommand()
    let pass = beginGPUCopyPass(command)
    var source = GPUTextureTransferInfo(transfer_buffer: cast[ptr GPUTransferBuffer](staging))
    var destination = GPUTextureRegion(texture: cast[ptr GPUTexture](result.gpu),
      w: uint32(width), h: uint32(height), d: 1)
    uploadToGPUTexture(pass, addr source, addr destination, false)
    endGPUCopyPass(pass)
    if not submitGPUCommandBuffer(command): failSDL("Submit 2D texture upload")
  except SDLError:
    artist.destroyTexture(result)
    raise

proc createTexture*(artist: Artist2D; width, height: int; pixels: openArray[uint8];
                    filter = linear): Texture2D =
  if pixels.len == 0 or pixels.len mod sizeof(ColorRGBA) != 0:
    raise newException(SDLError, "Expected tightly packed RGBA8 pixels")
  let rgbaPixels = cast[ptr UncheckedArray[ColorRGBA]](unsafeAddr pixels[0])
  artist.createTexture(width, height,
    rgbaPixels.toOpenArray(0, pixels.len div sizeof(ColorRGBA) - 1), filter)

proc loadTexture*(artist: Artist2D; path: string; filter = linear): Texture2D =
  artist.requireIdle()
  let source = sdl3_image.load(path.cstring)
  if source == nil: failSDL("Load image " & path)
  defer: destroySurface(source)
  let surface = convertSurface(source, PIXELFORMAT_RGBA32)
  if surface == nil: failSDL("Convert image " & path)
  defer: destroySurface(surface)
  let rowBytes = int(surface.w) * 4
  if surface.w <= 0 or surface.h <= 0 or int(surface.h) > int(high(int32)) div rowBytes:
    raise newException(SDLError, "Image is too large: " & path)
  if int(surface.pitch) == rowBytes:
    return artist.createTexture(surface.w, surface.h,
      surface.pixels.toOpenArray(0, rowBytes * int(surface.h) - 1), filter)
  var packed = newSeq[uint8](rowBytes * int(surface.h))
  for row in 0 ..< int(surface.h):
    copyMem(addr packed[row * rowBytes], addr surface.pixels[row * int(surface.pitch)], rowBytes)
  artist.createTexture(surface.w, surface.h, packed, filter)

func sprite*(texture: Texture2D; region: bumpy.Rect): Sprite =
  if texture == nil or texture.gpu == nil or not (region.x >= 0 and region.y >= 0 and
      region.w >= 1 and region.h >= 1 and region.x + region.w <= float32(texture.width) and
      region.y + region.h <= float32(texture.height)):
    raise newException(SDLError, "Sprite region lies outside its texture")
  Sprite(texture: texture, region: region)

func colorTarget(texture: GPUTexture; clear: Option[chroma.Color]): GPUColorTargetInfo =
  result = GPUColorTargetInfo(texture: cast[ptr GPUTexture](texture),
    load_op: GPU_LOADOP_LOAD, store_op: GPU_STOREOP_STORE)
  if clear.isSome:
    let color = premultiply(clear.get)
    result.load_op = GPU_LOADOP_CLEAR
    result.clear_color = FColor(r: color.r, g: color.g, b: color.b, a: color.a)

proc canvasBacking(artist: Artist2D; width, height: int; mode: FilterMode): Texture2D =
  result = artist.allocateTexture(width, height, mode, true)
  try:
    let command = artist.newCommand()
    var target = colorTarget(result.gpu, some(transparent2D))
    endGPURenderPass(beginGPURenderPass(command, addr target, 1, nil))
    if not submitGPUCommandBuffer(command): failSDL("Initialize 2D canvas")
  except SDLError:
    artist.destroyTexture(result)
    raise

proc createCanvas*(artist: Artist2D; width, height: int; filter = linear): Canvas =
  artist.requireIdle()
  Canvas(texture: artist.canvasBacking(width, height, filter))

proc resize*(artist: Artist2D; canvas: Canvas; width, height: int) =
  artist.requireIdle()
  if canvas == nil or not artist.owned(canvas.texture):
    raise newException(SDLError, "Invalid or foreign canvas")
  if width == canvas.texture.width and height == canvas.texture.height: return
  let replacement = artist.canvasBacking(width, height, canvas.filter)
  artist.destroyTexture(canvas.texture)
  canvas.texture = replacement

proc destroyCanvas*(artist: Artist2D; canvas: Canvas) =
  if canvas == nil: raise newException(SDLError, "Expected a canvas")
  artist.destroyTexture(canvas.texture)

proc close*(artist: Artist2D) =
  if artist == nil or artist.device == nil: return
  artist.recording = false
  for shader in artist.shaders.values: artist.releaseShader(shader)
  for texture in artist.textures.values: artist.releaseTexture(texture)
  for sampler in artist.samplers:
    if sampler != nil: freeSampler(artist.device, sampler)
  if artist.vertexBuffer != nil: releaseGPUBuffer(artist.device, artist.vertexBuffer)
  if artist.indexBuffer != nil: releaseGPUBuffer(artist.device, artist.indexBuffer)
  if artist.transfer != nil: releaseGPUTransferBuffer(artist.device, artist.transfer)
  if artist.claimed: releaseWindowFromGPUDevice(artist.device, artist.window)
  destroyGPUDevice(artist.device)
  artist.device = nil
  artist.textures.clear()
  artist.shaders.clear()
  artist.batches.setLen(0)
  artist.passes.setLen(0)
  artist.vertices = @[]
  artist.indices = @[]
  artist.path = @[]
  artist.strokeEdges = @[]
  artist.curves = default(typeof(artist.curves))

proc createArtist2D*(window: Window; logicalSize = vec2(1280, 720);
                     scaling = fillCrop; debug = false): Artist2D =
  if not (logicalSize.x > 0 and logicalSize.x < Inf and
          logicalSize.y > 0 and logicalSize.y < Inf):
    raise newException(SDLError, "Expected positive, finite logical dimensions")
  result = Artist2D(window: window, logicalSize: logicalSize, scaling: scaling)
  result.device = createGPUDevice(GPUShaderFormat(GPU_SHADERFORMAT_SPIRV), debug, "vulkan")
  if result.device == nil: failSDL("Create Vulkan 2D device")
  try:
    if window != nil:
      if not claimWindowForGPUDevice(result.device, window): failSDL("Claim 2D window")
      result.claimed = true
      result.windowFormat = getGPUSwapchainTextureFormat(result.device, window)
    for mode in FilterMode:
      let filter = if mode == nearest: GPU_FILTER_NEAREST else: GPU_FILTER_LINEAR
      var info = GPUSamplerCreateInfo(min_filter: filter, mag_filter: filter,
        address_mode_u: GPU_SAMPLERADDRESSMODE_CLAMP_TO_EDGE,
        address_mode_v: GPU_SAMPLERADDRESSMODE_CLAMP_TO_EDGE,
        address_mode_w: GPU_SAMPLERADDRESSMODE_CLAMP_TO_EDGE)
      result.samplers[mode] = makeSampler(result.device, addr info)
      if result.samplers[mode] == nil: failSDL("Create 2D sampler")
    result.builtin = result.createShader(builtinFragment)
    result.white = result.createTexture(1, 1, [rgba(255, 255, 255, 255)], nearest)
  except SDLError:
    result.close()
    raise

proc readPixels*(artist: Artist2D; canvas: Canvas): seq[ColorRGBX] =
  artist.requireIdle()
  if canvas == nil or not artist.owned(canvas.texture):
    raise newException(SDLError, "Invalid or foreign canvas")
  let width = canvas.texture.width.uint64
  let height = canvas.texture.height.uint64
  if height > high(uint32).uint64 div (4 * width):
    raise newException(SDLError, "Canvas is too large to read back")
  let byteCount = uint32(width * height * 4)
  var info = GPUTransferBufferCreateInfo(usage: GPU_TRANSFERBUFFERUSAGE_DOWNLOAD, size: byteCount)
  let staging = createGPUTransferBuffer(artist.device, addr info)
  if staging == nil: failSDL("Create canvas readback buffer")
  defer: releaseGPUTransferBuffer(artist.device, staging)
  let command = artist.newCommand()
  let pass = beginGPUCopyPass(command)
  var source = GPUTextureRegion(texture: cast[ptr GPUTexture](canvas.texture.gpu),
    w: uint32(width), h: uint32(height), d: 1)
  var destination = GPUTextureTransferInfo(transfer_buffer: cast[ptr GPUTransferBuffer](staging))
  downloadFromGPUTexture(pass, addr source, addr destination)
  endGPUCopyPass(pass)
  let fence = submitGPUCommandBufferAndAcquireFence(command)
  if fence == nil: failSDL("Submit canvas readback")
  defer: releaseGPUFence(artist.device, fence)
  if not waitForGPUFences(artist.device, true, [fence]): failSDL("Wait for canvas readback")
  let mapped = mapGPUTransferBuffer(artist.device, staging, false)
  if mapped == nil: failSDL("Map canvas readback")
  defer: unmapGPUTransferBuffer(artist.device, staging)
  result = newSeq[ColorRGBX](int(width * height))
  copyMem(addr result[0], mapped, int(byteCount))
