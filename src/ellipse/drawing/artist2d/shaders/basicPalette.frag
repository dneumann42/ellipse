#version 450
// Built-in basic shader with palette enforcement: the sampled,
// tint-multiplied premultiplied color is un-premultiplied, snapped to
// the nearest palette entry (palette texture at set 2, binding 1;
// entry count in the set 3 params vec4 x), and re-premultiplied.
// Alpha passes through untouched, so transparent texels stay
// transparent and anti-aliased coverage keeps its ramp.
layout(set=2,binding=0) uniform sampler2D image;
layout(set=2,binding=1) uniform sampler2D paletteImage;
layout(set=3,binding=0,std140) uniform PaletteInfo { vec4 info; };
layout(location=0) in vec2 sampleUV;
layout(location=1) in vec4 color;
layout(location=2) flat in vec4 uvBounds;
layout(location=0) out vec4 outputColor;

vec4 enforcePalette(vec4 premult) {
    float alpha = premult.a;
    vec3 straight = alpha > 0.0 ? premult.rgb / alpha : vec3(0.0);
    vec3 best = vec3(0.0);
    float bestDistance = 1e30;
    int count = int(info.x + 0.5);
    for (int i = 0; i < count; i++) {
        vec3 candidate = texelFetch(paletteImage, ivec2(i, 0), 0).rgb;
        vec3 delta = straight - candidate;
        float distance = dot(delta, delta);
        if (distance < bestDistance) {
            bestDistance = distance;
            best = candidate;
        }
    }
    return vec4(best * alpha, alpha);
}

void main() {
    vec4 source = texture(image, clamp(sampleUV, uvBounds.xy, uvBounds.zw)) * color;
    outputColor = enforcePalette(source);
}
