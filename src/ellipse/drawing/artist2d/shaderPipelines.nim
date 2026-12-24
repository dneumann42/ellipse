const
  BuiltinVertex = staticRead("shaders/basic.vert.spv")
  BuiltinFragment = staticRead("shaders/basic.frag.spv")
  BasicPaletteFragment = staticRead("shaders/basicPalette.frag.spv")
  SdfPaletteFragment = staticRead("shaders/sdfPalette.frag.spv")
  SdfVertex = staticRead("shaders/sdf.vert.spv")
  SdfFragment = staticRead("shaders/sdf.frag.spv")

proc compileStage(artist: Artist2D; code: string; stage: GPUShaderStage;
                  uniforms, samplers: uint32): GPUShader =
  if code.len < 20 or code.len mod 4 != 0 or code[0..3] != "\x03\x02\x23\x07":
    raise newException(SDLError, "Expected a SPIR-V shader binary")
  var words = newSeq[uint32](code.len div 4)
  copyMem(addr words[0], unsafeAddr code[0], code.len)
  var info = GPUShaderCreateInfo(code_size: csize_t(code.len),
    code: cast[ptr UncheckedArray[uint8]](addr words[0]), entrypoint: "main",
    format: GPUShaderFormat(GPU_SHADERFORMAT_SPIRV), stage: stage,
    num_samplers: samplers, num_uniform_buffers: uniforms)
  result = createGPUShader(artist.device, addr info)
  if result == nil: failSDL("Create 2D shader stage")

proc createShader*(artist: Artist2D; fragmentSpirv: string;
                  vertexSpirv = ""; fragmentParams = false;
                  fragmentSamplers = 1'u32): Shader2D =
  artist.requireIdle()
  result = Shader2D(owner: cast[pointer](artist), params: fragmentParams)
  result.vertex = artist.compileStage(
    (if vertexSpirv.len == 0: BuiltinVertex else: vertexSpirv),
    GPU_SHADERSTAGE_VERTEX, 1, 0)
  try:
    result.fragment = artist.compileStage(fragmentSpirv, GPU_SHADERSTAGE_FRAGMENT,
      uint32(fragmentParams), fragmentSamplers)
  except SDLError:
    releaseGPUShader(artist.device, result.vertex)
    raise
  artist.shaders[cast[pointer](result)] = result

proc releaseShader(artist: Artist2D; shader: Shader2D) =
  for pipeline in shader.pipelines.values:
    releaseGPUGraphicsPipeline(artist.device, pipeline)
  shader.pipelines.clear()
  releaseGPUShader(artist.device, shader.fragment)
  releaseGPUShader(artist.device, shader.vertex)
  shader.vertex = nil
  shader.fragment = nil

proc destroyShader*(artist: Artist2D; shader: Shader2D) =
  artist.requireIdle()
  let key = cast[pointer](shader)
  if not artist.shaders.hasKey(key):
    raise newException(SDLError, "Invalid or foreign shader")
  artist.releaseShader(shader)
  artist.shaders.del(key)

proc pipelineFor(artist: Artist2D; shader: Shader2D;
                 format: GPUTextureFormat; blend = true): GPUGraphicsPipeline =
  result = shader.pipelines.getOrDefault((format, blend))
  if result != nil: return
  var buffer = GPUVertexBufferDescription(pitch: uint32(sizeof(Vertex2D)))
  var attributes = [
    GPUVertexAttribute(location: 0, format: GPU_VERTEXELEMENTFORMAT_FLOAT2,
      offset: uint32(offsetOf(Vertex2D, position))),
    GPUVertexAttribute(location: 1, format: GPU_VERTEXELEMENTFORMAT_FLOAT2,
      offset: uint32(offsetOf(Vertex2D, uv))),
    GPUVertexAttribute(location: 2, format: GPU_VERTEXELEMENTFORMAT_FLOAT4,
      offset: uint32(offsetOf(Vertex2D, color))),
    GPUVertexAttribute(location: 3, format: GPU_VERTEXELEMENTFORMAT_FLOAT4,
      offset: uint32(offsetOf(Vertex2D, bounds)))]
  var target = GPUColorTargetDescription(format: format,
    blend_state: GPUColorTargetBlendState(enable_blend: blend,
      src_color_blendfactor: GPU_BLENDFACTOR_ONE,
      dst_color_blendfactor: GPU_BLENDFACTOR_ONE_MINUS_SRC_ALPHA,
      color_blend_op: GPU_BLENDOP_ADD,
      src_alpha_blendfactor: GPU_BLENDFACTOR_ONE,
      dst_alpha_blendfactor: GPU_BLENDFACTOR_ONE_MINUS_SRC_ALPHA,
      alpha_blend_op: GPU_BLENDOP_ADD))
  var info = GPUGraphicsPipelineCreateInfo(
    vertex_shader: cast[ptr GPUShader](shader.vertex),
    fragment_shader: cast[ptr GPUShader](shader.fragment),
    primitive_type: GPU_PRIMITIVETYPE_TRIANGLELIST,
    vertex_input_state: GPUVertexInputState(
      vertex_buffer_descriptions: cast[ptr UncheckedArray[GPUVertexBufferDescription]](addr buffer),
      num_vertex_buffers: 1,
      vertex_attributes: cast[ptr UncheckedArray[GPUVertexAttribute]](addr attributes[0]),
      num_vertex_attributes: uint32(attributes.len)),
    target_info: GPUGraphicsPipelineTargetInfo(
      color_target_descriptions: cast[ptr UncheckedArray[GPUColorTargetDescription]](addr target),
      num_color_targets: 1))
  result = createGPUGraphicsPipeline(artist.device, addr info)
  if result == nil: failSDL("Create 2D graphics pipeline")
  shader.pipelines[(format, blend)] = result
