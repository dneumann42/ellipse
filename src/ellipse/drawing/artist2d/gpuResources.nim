proc makeSampler(device: GPUDevice; info: ptr GPUSamplerCreateInfo): ptr GPUSampler
  {.cdecl, importc: "SDL_CreateGPUSampler", dynlib: sdl3.LibName.}
proc freeSampler(device: GPUDevice; sampler: ptr GPUSampler)
  {.cdecl, importc: "SDL_ReleaseGPUSampler", dynlib: sdl3.LibName.}

func size*(texture: Texture2D): Vec2 = vec2(float32(texture.width), float32(texture.height))
func size*(canvas: Canvas): Vec2 = canvas.texture.size
func texture*(canvas: Canvas): Texture2D = canvas.texture
func filter*(canvas: Canvas): FilterMode = canvas.texture.filter
proc `filter=`*(canvas: Canvas; mode: FilterMode) = canvas.texture.filter = mode
func texture*(sprite: Sprite): Texture2D = sprite.texture
func region*(sprite: Sprite): bumpy.Rect = sprite.region

func owned(artist: Artist2D; texture: Texture2D): bool =
  texture != nil and texture.gpu != nil and texture.owner == cast[pointer](artist)

proc allocateTexture(artist: Artist2D; width, height: int; filter: FilterMode;
                     target: bool; format = CanvasFormat): Texture2D =
  if width <= 0 or height <= 0 or width.uint64 > high(uint32).uint64 or
      height.uint64 > high(uint32).uint64:
    raise newException(SDLError, "Invalid 2D texture dimensions")
  let usage = GPU_TEXTUREUSAGE_SAMPLER or
    (if target: GPU_TEXTUREUSAGE_COLOR_TARGET else: 0'u)
  var info = GPUTextureCreateInfo(format: format, usage: GPUTextureUsageFlags(usage),
    width: uint32(width), height: uint32(height), layer_count_or_depth: 1, num_levels: 1)
  let gpu = createGPUTexture(artist.device, addr info)
  if gpu == nil: failSDL("Create 2D texture")
  result = Texture2D(gpu: gpu, owner: cast[pointer](artist), width: width, height: height,
    format: format, filter: filter)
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

proc uploadPixels(artist: Artist2D; texture: Texture2D; x, y, width, height: int;
                  pixels: openArray[ColorRGBA]; stride: int) =
  if texture.format != CanvasFormat:
    raise newException(SDLError, "Expected an RGBA8 texture for pixel upload")
  var info = GPUTransferBufferCreateInfo(size: uint32(width * height * sizeof(ColorRGBA)))
  let staging = createGPUTransferBuffer(artist.device, addr info)
  if staging == nil: failSDL("Create texture staging buffer")
  defer: releaseGPUTransferBuffer(artist.device, staging)
  let mapped = cast[ptr UncheckedArray[ColorRGBX]](mapGPUTransferBuffer(artist.device, staging, false))
  if mapped == nil: failSDL("Map texture staging buffer")
  for row in 0 ..< height:
    for col in 0 ..< width:
      mapped[row * width + col] = pixels[(y + row) * stride + x + col].rgbx
  unmapGPUTransferBuffer(artist.device, staging)
  let command = artist.newCommand()
  let pass = beginGPUCopyPass(command)
  var source = GPUTextureTransferInfo(transfer_buffer: cast[ptr GPUTransferBuffer](staging))
  var destination = GPUTextureRegion(texture: cast[ptr GPUTexture](texture.gpu),
    x: uint32(x), y: uint32(y), w: uint32(width), h: uint32(height), d: 1)
  uploadToGPUTexture(pass, addr source, addr destination, false)
  endGPUCopyPass(pass)
  if not submitGPUCommandBuffer(command): failSDL("Submit 2D texture upload")

proc createTexture*(artist: Artist2D; width, height: int; pixels: openArray[ColorRGBA];
                    filter = Linear): Texture2D =
  artist.requireDevice()
  if width <= 0 or height <= 0 or width > int(high(int32)) div 4 or
      height > int(high(int32)) div (width * 4) or pixels.len != width * height:
    raise newException(SDLError, "Expected tightly packed RGBA8 pixels")
  result = artist.allocateTexture(width, height, filter, false)
  try:
    artist.uploadPixels(result, 0, 0, width, height, pixels, width)
  except SDLError:
    artist.releaseTexture(result)
    artist.textures.del(cast[pointer](result))
    raise

proc updateTexture*(artist: Artist2D; texture: Texture2D; area: tuple[x, y, w, h: int];
                    pixels: openArray[ColorRGBA]) =
  artist.requireDevice()
  if not artist.owned(texture):
    raise newException(SDLError, "Invalid or foreign texture")
  if pixels.len != texture.width * texture.height or area.w <= 0 or area.h <= 0 or
      area.x < 0 or area.y < 0 or area.x + area.w > texture.width or
      area.y + area.h > texture.height:
    raise newException(SDLError, "Texture update lies outside its texture")
  artist.uploadPixels(texture, area.x, area.y, area.w, area.h, pixels, texture.width)

proc createTexture*(artist: Artist2D; width, height: int; pixels: openArray[uint8];
                    filter = Linear): Texture2D =
  if pixels.len == 0 or pixels.len mod sizeof(ColorRGBA) != 0:
    raise newException(SDLError, "Expected tightly packed RGBA8 pixels")
  let rgbaPixels = cast[ptr UncheckedArray[ColorRGBA]](unsafeAddr pixels[0])
  artist.createTexture(width, height,
    rgbaPixels.toOpenArray(0, pixels.len div sizeof(ColorRGBA) - 1), filter)

proc textureFromSurface(artist: Artist2D; source: ptr Surface; description: string;
                         filter: FilterMode): Texture2D =
  let surface = convertSurface(source, PIXELFORMAT_RGBA32)
  if surface == nil: failSDL("Convert image " & description)
  defer: destroySurface(surface)
  if surface.w <= 0 or surface.h <= 0:
    raise newException(SDLError, "Invalid image dimensions: " & description)
  let rowBytes = int(surface.w) * 4
  if int(surface.h) > int(high(int32)) div rowBytes:
    raise newException(SDLError, "Image is too large: " & description)
  if int(surface.pitch) == rowBytes:
    return artist.createTexture(surface.w, surface.h,
      surface.pixels.toOpenArray(0, rowBytes * int(surface.h) - 1), filter)
  var packed = newSeq[uint8](rowBytes * int(surface.h))
  for row in 0 ..< int(surface.h):
    copyMem(addr packed[row * rowBytes], addr surface.pixels[row * int(surface.pitch)], rowBytes)
  artist.createTexture(surface.w, surface.h, packed, filter)

proc loadTexture*(artist: Artist2D; path: string; filter = Linear): Texture2D =
  artist.requireIdle()
  let source = sdl3_image.load(path.cstring)
  if source == nil: failSDL("Load image " & path)
  defer: destroySurface(source)
  artist.textureFromSurface(source, path, filter)

proc loadTextureIO*(artist: Artist2D; stream: IOStream; closeStream: bool;
                    filter = Linear): Texture2D =
  artist.requireIdle()
  let source = sdl3_image.loadIO(stream, closeStream)
  if source == nil: failSDL("Load image data")
  defer: destroySurface(source)
  artist.textureFromSurface(source, "image data", filter)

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

proc canvasBacking(artist: Artist2D; width, height: int; mode: FilterMode;
                   format: GPUTextureFormat): Texture2D =
  result = artist.allocateTexture(width, height, mode, true, format)
  try:
    let command = artist.newCommand()
    var target = colorTarget(result.gpu, some(Transparent2D))
    endGPURenderPass(beginGPURenderPass(command, addr target, 1, nil))
    if not submitGPUCommandBuffer(command): failSDL("Initialize 2D canvas")
  except SDLError:
    artist.destroyTexture(result)
    raise

proc createCanvas*(artist: Artist2D; width, height: int; filter = Linear;
                   highPrecision = false): Canvas =
  artist.requireIdle()
  let format = if highPrecision: GPU_TEXTUREFORMAT_R16G16B16A16_FLOAT else: CanvasFormat
  Canvas(texture: artist.canvasBacking(width, height, filter, format))

proc resize*(artist: Artist2D; canvas: Canvas; width, height: int) =
  artist.requireIdle()
  if canvas == nil or not artist.owned(canvas.texture):
    raise newException(SDLError, "Invalid or foreign canvas")
  if width == canvas.texture.width and height == canvas.texture.height: return
  let Replacement = artist.canvasBacking(width, height, canvas.filter, canvas.texture.format)
  artist.destroyTexture(canvas.texture)
  canvas.texture = Replacement

proc fitCanvas*(artist: Artist2D; canvas: Canvas; width, height: int;
                  filter = Nearest): Canvas =
  ## Creates the canvas when nil (applying filter) or resizes
  ## it to the exact texel size when mismatched; returns the
  ## canvas to keep. Idle-artist only, like create/resize.
  if canvas.isNil:
    result = artist.createCanvas(width, height, filter)
  else:
    result = canvas
    if canvas.texture.width != width or canvas.texture.height != height:
      artist.resize(canvas, width, height)

proc destroyCanvas*(artist: Artist2D; canvas: Canvas) =
  if canvas == nil: raise newException(SDLError, "Expected a canvas")
  artist.destroyTexture(canvas.texture)

var sharedDevices: array[bool, tuple[device: GPUDevice, users: int]]

proc acquireDevice(debug: bool): GPUDevice =
  {.cast(gcsafe).}:
    if sharedDevices[debug].users == 0:
      let device = createGPUDevice(GPUShaderFormat(GPU_SHADERFORMAT_SPIRV),
                                   debug, "vulkan")
      if device == nil: failSDL("Create Vulkan 2D device")
      sharedDevices[debug].device = device
    inc sharedDevices[debug].users
    result = sharedDevices[debug].device

proc releaseDevice(device: GPUDevice) =
  {.cast(gcsafe).}:
    for debug in [false, true]:
      if sharedDevices[debug].users > 0 and sharedDevices[debug].device == device:
        dec sharedDevices[debug].users
        if sharedDevices[debug].users == 0:
          destroyGPUDevice(device)
          sharedDevices[debug].device = nil
        return
    destroyGPUDevice(device)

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
  artist.claimed = false
  releaseDevice(artist.device)
  artist.device = nil
  artist.textures.clear()
  artist.shaders.clear()
  artist.builtinPalette = nil
  artist.builtinSdfPalette = nil
  artist.paletteTexture = nil
  artist.paletteColors = @[]
  artist.batches.setLen(0)
  artist.passes.setLen(0)
  artist.vertices = @[]
  artist.indices = @[]
  artist.path = @[]
  artist.strokeEdges = @[]
  artist.curves = default(typeof(artist.curves))

proc createArtist2D*(window: Window; logicalSize = vec2(1280, 720);
                     scaling = Fit; debug = false): Artist2D =
  if not (logicalSize.x > 0 and logicalSize.x < Inf and
          logicalSize.y > 0 and logicalSize.y < Inf):
    raise newException(SDLError, "Expected positive, finite logical dimensions")
  result = Artist2D(window: window, logicalSize: logicalSize, scaling: scaling)
  result.device = acquireDevice(debug)
  try:
    if window != nil:
      if not claimWindowForGPUDevice(result.device, window): failSDL("Claim 2D window")
      result.claimed = true
      if windowSupportsGPUPresentMode(result.device, window,
          GPU_PRESENTMODE_MAILBOX) and
          setGPUSwapchainParameters(result.device, window,
            GPU_SWAPCHAINCOMPOSITION_SDR, GPU_PRESENTMODE_MAILBOX):
        discard setGPUAllowedFramesInFlight(result.device, 3'u32)
      result.windowFormat = getGPUSwapchainTextureFormat(result.device, window)
    for mode in FilterMode:
      let filter = if mode == Nearest: GPU_FILTER_NEAREST else: GPU_FILTER_LINEAR
      var info = GPUSamplerCreateInfo(min_filter: filter, mag_filter: filter,
        address_mode_u: GPU_SAMPLERADDRESSMODE_CLAMP_TO_EDGE,
        address_mode_v: GPU_SAMPLERADDRESSMODE_CLAMP_TO_EDGE,
        address_mode_w: GPU_SAMPLERADDRESSMODE_CLAMP_TO_EDGE)
      result.samplers[mode] = makeSampler(result.device, addr info)
      if result.samplers[mode] == nil: failSDL("Create 2D sampler")
    result.builtin = result.createShader(BuiltinFragment)
    result.builtinSdf = result.createShader(SdfFragment, SdfVertex)
    result.white = result.createTexture(1, 1, [rgba(255, 255, 255, 255)], Nearest)
  except SDLError:
    result.close()
    raise

proc readPixels*(artist: Artist2D; canvas: Canvas): seq[ColorRGBX] =
  artist.requireIdle()
  if canvas == nil or not artist.owned(canvas.texture):
    raise newException(SDLError, "Invalid or foreign canvas")
  if canvas.texture.format != CanvasFormat:
    raise newException(SDLError, "Expected an RGBA8 canvas for pixel readback")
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

type PixelReadback* = object
  device: GPUDevice
  staging: GPUTransferBuffer
  fence: GPUFence
  bytes: int

proc close*(readback: var PixelReadback) =
  if readback.fence != nil: releaseGPUFence(readback.device, readback.fence)
  if readback.staging != nil: releaseGPUTransferBuffer(readback.device, readback.staging)
  readback = default(PixelReadback)

proc readbackRects*(artist: Artist2D; canvas: Canvas;
                    rects: openArray[bumpy.Rect]): PixelReadback =
  artist.requireIdle()
  if canvas == nil or not artist.owned(canvas.texture):
    raise newException(SDLError, "Invalid or foreign canvas")
  if canvas.texture.format != CanvasFormat:
    raise newException(SDLError, "Expected an RGBA8 canvas for pixel readback")
  let canvasW = canvas.texture.width
  let canvasH = canvas.texture.height
  var totalBytes: uint64 = 0
  for r in rects:
    if r.w <= 0 or r.h <= 0: continue
    let x = int(r.x)
    let y = int(r.y)
    let w = int(r.w)
    let h = int(r.h)
    if x < 0 or y < 0 or w < 1 or h < 1 or x + w > canvasW or y + h > canvasH:
      raise newException(SDLError, "Readback rect outside canvas")
    totalBytes += uint64(w) * uint64(h) * 4
  if totalBytes == 0: return
  if totalBytes > high(uint32).uint64:
    raise newException(SDLError, "Canvas is too large to read back")
  var info = GPUTransferBufferCreateInfo(usage: GPU_TRANSFERBUFFERUSAGE_DOWNLOAD,
                                         size: uint32(totalBytes))
  let staging = createGPUTransferBuffer(artist.device, addr info)
  if staging == nil: failSDL("Create canvas readback buffer")
  var submitted = false
  defer:
    if not submitted: releaseGPUTransferBuffer(artist.device, staging)
  let command = artist.newCommand()
  let pass = beginGPUCopyPass(command)
  var offset: uint32 = 0
  for r in rects:
    if r.w <= 0 or r.h <= 0: continue
    var source = GPUTextureRegion(texture: cast[ptr GPUTexture](canvas.texture.gpu),
      x: uint32(int(r.x)), y: uint32(int(r.y)),
      w: uint32(int(r.w)), h: uint32(int(r.h)), d: 1)
    var destination = GPUTextureTransferInfo(
      transfer_buffer: cast[ptr GPUTransferBuffer](staging),
      offset: offset, pixels_per_row: uint32(int(r.w)),
      rows_per_layer: uint32(int(r.h)))
    downloadFromGPUTexture(pass, addr source, addr destination)
    offset += uint32(int(r.w) * int(r.h) * 4)
  endGPUCopyPass(pass)
  let fence = submitGPUCommandBufferAndAcquireFence(command)
  if fence == nil: failSDL("Submit canvas readback")
  submitted = true
  result = PixelReadback(device: artist.device, staging: staging,
    fence: fence, bytes: int(totalBytes))

proc finish*(readback: var PixelReadback): seq[byte] =
  if readback.fence == nil: return
  defer: readback.close()
  if not waitForGPUFences(readback.device, true, [readback.fence]):
    failSDL("Wait for canvas readback")
  let mapped = mapGPUTransferBuffer(readback.device, readback.staging, false)
  if mapped == nil: failSDL("Map canvas readback")
  defer: unmapGPUTransferBuffer(readback.device, readback.staging)
  result = newSeqUninit[byte](readback.bytes)
  copyMem(addr result[0], mapped, readback.bytes)

proc readPixelsRects*(artist: Artist2D; canvas: Canvas;
                      rects: openArray[bumpy.Rect]): seq[byte] =
  var readback = artist.readbackRects(canvas, rects)
  readback.finish()

proc updatePixelTexture*(artist: Artist2D; texture: Texture2D; extent: Vec2;
                         stride: int; pixels: openArray[byte];
                         rects: openArray[bumpy.Rect]): Texture2D =
  ## Pixels are already premultiplied. Keep the backing on shrink and copy it
  ## only on capacity growth. Submit the Replacement and all uploads together.
  artist.requireIdle()
  if rects.len == 0: return texture
  let w = int(extent.x)
  let h = int(extent.y)
  if texture != nil and (not artist.owned(texture) or texture.format != CanvasFormat):
    raise newException(SDLError, "Invalid RGBA8 stream texture")
  result = texture
  let grow = texture == nil or w > texture.width or h > texture.height
  if grow:
    let width = if texture == nil: w else: max(w, texture.width)
    let height = if texture == nil: h else: max(h, texture.height)
    result = artist.allocateTexture(((width + 255) div 256) * 256,
      ((height + 255) div 256) * 256, Nearest, false)
  var committed = false
  defer:
    if grow:
      if committed:
        if texture != nil: artist.destroyTexture(texture)
      else:
        artist.destroyTexture(result)
  var total = 0
  for r in rects: total += int(r.w) * int(r.h) * 4
  var info = GPUTransferBufferCreateInfo(size: uint32(total))
  let staging = createGPUTransferBuffer(artist.device, addr info)
  if staging == nil: failSDL("Create stream texture staging buffer")
  defer: releaseGPUTransferBuffer(artist.device, staging)
  let mapped = cast[ptr UncheckedArray[byte]](
    mapGPUTransferBuffer(artist.device, staging, false))
  if mapped == nil: failSDL("Map stream texture staging buffer")
  var offset = 0
  for r in rects:
    let rowBytes = int(r.w) * 4
    for row in 0 ..< int(r.h):
      let src = ((int(r.y) + row) * stride + int(r.x)) * 4
      copyMem(addr mapped[offset], unsafeAddr pixels[src], rowBytes)
      offset += rowBytes
  unmapGPUTransferBuffer(artist.device, staging)
  let command = artist.newCommand()
  let pass = beginGPUCopyPass(command)
  if grow and texture != nil:
    var source = GPUTextureLocation(texture: cast[ptr GPUTexture](texture.gpu))
    var destination = GPUTextureLocation(texture: cast[ptr GPUTexture](result.gpu))
    copyGPUTextureToTexture(pass, addr source, addr destination,
      uint32(min(w, texture.width)), uint32(min(h, texture.height)), 1, false)
  offset = 0
  for r in rects:
    var source = GPUTextureTransferInfo(transfer_buffer: cast[ptr GPUTransferBuffer](staging),
      offset: uint32(offset), pixels_per_row: uint32(r.w), rows_per_layer: uint32(r.h))
    var destination = GPUTextureRegion(texture: cast[ptr GPUTexture](result.gpu),
      x: uint32(r.x), y: uint32(r.y), w: uint32(r.w), h: uint32(r.h), d: 1)
    uploadToGPUTexture(pass, addr source, addr destination, false)
    offset += int(r.w) * int(r.h) * 4
  endGPUCopyPass(pass)
  if not submitGPUCommandBuffer(command): failSDL("Submit stream texture updates")
  committed = true
