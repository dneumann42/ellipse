type
  FilterMode* = enum Nearest, Linear
  ShaderParams* = array[4, Vec4]
  Texture2D* = ref object
    gpu: GPUTexture
    owner: pointer
    width, height: int
    format: GPUTextureFormat
    filter*: FilterMode
  Canvas* = ref object
    texture: Texture2D
  Sprite* = object
    texture: Texture2D
    region: bumpy.Rect
  Shader2D* = ref object
    vertex, fragment: GPUShader
    owner: pointer
    params: bool
    pipelines: Table[tuple[format: GPUTextureFormat, blend: bool], GPUGraphicsPipeline]
  DrawOptions* = object
    rotation*: float32
    origin*: Option[Vec2]
    flipX*, flipY*: bool
    tint*: Option[chroma.Color]
    filter*: Option[FilterMode]
    shader*: Shader2D
    params*: ShaderParams
  Vertex2D* = object
    position*, uv*: Vec2
    color*: chroma.Color
    bounds: Vec4
  Batch = object
    clip: Option[bumpy.Rect]
    texture: Texture2D
    pipeline: GPUGraphicsPipeline
    shader: Shader2D
    filter: FilterMode
    blend: bool
    usesParams: bool
    palette: bool
    params: ShaderParams
    first, count: uint32
  TargetPass = object
    target: Canvas
    first: int
    clear: Option[chroma.Color]
    logical: Option[Vec2]
    scaling: Option[ScalingMode]
    origin: Vec2
    windowPixels: Option[Vec2]
    deviceScale: float32
  FrameStats* = object
    draws*, uploads*, passes*: int
    acquireNs*, endFrameNs*, uploadNs*, submitNs*: int64
    swapW*, swapH*: uint32
    windowExtentChanged*: bool
  Artist2D* = ref object
    device: GPUDevice
    window: Window
    claimed, recording: bool
    clip: Option[bumpy.Rect]
    logicalSize: Vec2
    scaling: ScalingMode
    windowFormat: GPUTextureFormat
    textures: Table[pointer, Texture2D]
    shaders: Table[pointer, Shader2D]
    builtin, builtinSdf: Shader2D
    builtinPalette, builtinSdfPalette: Shader2D
    paletteTexture: Texture2D
    paletteColors: seq[chroma.Color]
    white: Texture2D
    samplers: array[FilterMode, ptr GPUSampler]
    vertices: seq[Vertex2D]
    indices: seq[uint32]
    batches: seq[Batch]
    passes: seq[TargetPass]
    transfer: GPUTransferBuffer
    vertexBuffer, indexBuffer: GPUBuffer
    transferCapacity, vertexCapacity, indexCapacity: uint32
    curves: array[129, seq[Vec2]]
    curveScale: Vec2
    path: seq[Vec2]
    strokeEdges: seq[tuple[leftStart, rightStart, leftEnd, rightEnd: Vec2]]
    frameStats: FrameStats

static:
  doAssert sizeof(Vec2) == 8
  doAssert sizeof(Vec4) == 16
  doAssert sizeof(chroma.Color) == 16
  doAssert offsetOf(chroma.Color, r) == 0
  doAssert offsetOf(chroma.Color, g) == 4
  doAssert offsetOf(chroma.Color, b) == 8
  doAssert offsetOf(chroma.Color, a) == 12
  doAssert sizeof(ColorRGBA) == 4
  doAssert sizeof(ColorRGBX) == 4
  doAssert offsetOf(ColorRGBA, r) == 0 and offsetOf(ColorRGBA, g) == 1 and
    offsetOf(ColorRGBA, b) == 2 and offsetOf(ColorRGBA, a) == 3
  doAssert offsetOf(ColorRGBX, r) == 0 and offsetOf(ColorRGBX, g) == 1 and
    offsetOf(ColorRGBX, b) == 2 and offsetOf(ColorRGBX, a) == 3
  doAssert sizeof(ShaderParams) == 64
  doAssert offsetOf(Vertex2D, uv) == 8
  doAssert offsetOf(Vertex2D, color) == 16
  doAssert offsetOf(Vertex2D, bounds) == 32
  doAssert sizeof(Vertex2D) == 48

const
  White2D* = color(1, 1, 1)
  Transparent2D* = color(0, 0, 0, 0)
  Black2D* = color(0, 0, 0)
  CanvasFormat = GPU_TEXTUREFORMAT_R8G8B8A8_UNORM

func premultiply(color: chroma.Color): chroma.Color =
  chroma.color(color.r * color.a, color.g * color.a, color.b * color.a, color.a)

func modulate(base, tint: chroma.Color): chroma.Color =
  color(base.r * tint.r, base.g * tint.g, base.b * tint.b, base.a * tint.a)

proc requireIdle(artist: Artist2D) =
  if artist == nil or artist.device == nil or artist.recording:
    raise newException(SDLError, "Expected an open Artist2D between frames")

proc requireDevice(artist: Artist2D) =
  if artist == nil or artist.device == nil:
    raise newException(SDLError, "Expected an open Artist2D")

proc requireFrame(artist: Artist2D) =
  if artist == nil or not artist.recording:
    raise newException(SDLError, "Expected an active Artist2D frame")
