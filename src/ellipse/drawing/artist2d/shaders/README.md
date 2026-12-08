# Artist2D shaders

Artist2D accepts Vulkan SPIR-V with the entry point `main`. Pass the
fragment binary to `createShader`, optionally providing a custom vertex binary.
Create shaders and textures between frames and destroy them explicitly when
finished. Closing the artist also frees any resources it still owns.

| Vertex input location | GLSL type | Value |
| --- | --- | --- |
| 0 | vec2 | Position in target logical units |
| 1 | vec2 | Normalized texture coordinates |
| 2 | vec4 | Premultiplied RGBA tint |
| 3 | vec4 | Region's minimum and maximum sample UV |

The vertex projection is a std140 vec4 at set 1, binding 0. Multiply XY
by its first two components and add its last two components. The built-in
vertex shader passes UV, tint, and flat UV bounds to fragment locations
0, 1, and 2 respectively. Supply the same outputs from a custom vertex
shader when pairing it with a fragment shader that uses those inputs.

Bind one sampler2D at fragment set 2, binding 0. Solid shapes bind a white
texture. Keep UV clamping when an effect should sample exclusively from
its atlas region. Fragment outputs and sampled textures use premultiplied
alpha. With `fragmentParams = true`, declare four std140 vec4s at
fragment set 3, binding 0 and pass four vmath `Vec4` values through `DrawOptions.params`.
Parameter values are copied when the draw is queued.

Regenerate the embedded binaries from this directory using:

```sh
glslangValidator -V basic.vert -o basic.vert.spv
glslangValidator -V basic.frag -o basic.frag.spv
spirv-val basic.vert.spv
spirv-val basic.frag.spv
```
