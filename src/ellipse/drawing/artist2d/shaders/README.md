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
glslangValidator -V sdf.vert -o sdf.vert.spv
glslangValidator -V sdf.frag -o sdf.frag.spv
glslangValidator -V basicPalette.frag -o basicPalette.frag.spv
glslangValidator -V sdfPalette.frag -o sdfPalette.frag.spv
spirv-val basic.vert.spv
spirv-val basic.frag.spv
spirv-val sdf.vert.spv
spirv-val sdf.frag.spv
spirv-val basicPalette.frag.spv
spirv-val sdfPalette.frag.spv
```

## Built-in SDF shader

Axis-aligned rects, rounded rects, ellipses and circles (fills and
strokes) and soft rounded-rect shadows are drawn with the sdf pair
instead of polygon triangulation, so their edges get analytic coverage:
a signed-distance ramp one device pixel wide (fwidth(sd)), which keeps
integer-aligned edges bit-exact and gives fractional edges a single
part-covered pixel row at any scale.

The SDF vertex format reuses the basic one: uv carries shape-local
coordinates (vertex position minus the shape centre, interpolated across
the quad) and the flat bounds attribute packs the shape from
shapeGeometry:

- (halfW, halfH, cornerRadius, 0): rounded-rect fill
- (halfW, halfH, cornerRadius, halfThickness): rounded-rect stroke
- (halfW, halfH, cornerRadius, -blur): soft shadow (Gaussian falloff)
- (radiusX, radiusY, -1, ...): ellipse, same mode in the last slot

Rotated, flipped, or custom-shader draws keep the polygon/texture paths.
fillRoundedRectShadow is the public entry point for soft shadows.

## Palette enforcement variants

basicPalette.frag and sdfPalette.frag are the builtin pair with
palette enforcement (Artist2D.setPalette): after the normal
texture*tint*coverage product, the premultiplied color is
un-premultiplied, snapped to the nearest entry of a 1 x N palette
texture (fragment sampler set 2, binding 1; entry count in the
set 3 params vec4 x component), and re-premultiplied. Alpha passes
through unchanged. The CPU mirror is nearestPaletteColor in
paletteEnforcement.nim. Custom shaders never bind these variants,
so they bypass enforcement by design.


