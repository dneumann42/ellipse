#version 450
// Analytic anti-aliasing for axis-aligned UI shapes.
//
// The vertex UV attribute carries shape-local coordinates (position minus
// the shape centre, so it interpolates exactly across the quad) and the
// flat bounds attribute packs the shape, walked through in shapeGeometry:
//
//   rect shapes:    bounds = (halfWidth, halfHeight, cornerRadius, mode)
//   ellipse shapes: bounds = (radiusX, radiusY, -1 sentinel, mode)
//
// where mode > 0 is a stroke half-thickness, mode < 0 is minus a shadow
// blur radius, and mode == 0 is a plain fill. Coverage is derived from the
// signed distance to the shape edge, ramped over one device pixel via
// fwidth(sd), so edges land on a single partially covered pixel row at any
// scale -- no polygon faceting, no MSAA resolve, and integer-aligned edges
// stay bit-exact (coverage is exactly 0 or 1 a half pixel from the edge).
layout(set=2,binding=0) uniform sampler2D image;
layout(set=2,binding=1) uniform sampler2D paletteImage;
layout(set=3,binding=0,std140) uniform PaletteInfo { vec4 paletteInfo; };
layout(location=0) in vec2 sampleUV;
layout(location=1) in vec4 color;
layout(location=2) flat in vec4 shape;
layout(location=3) in vec2 fragPos;
layout(location=0) out vec4 outputColor;

float smooth01(float x) { return x * x * (3.0 - 2.0 * x); }

vec4 enforcePalette(vec4 premult) {
    float alpha = premult.a;
    vec3 straight = alpha > 0.0 ? premult.rgb / alpha : vec3(0.0);
    vec3 best = vec3(0.0);
    float bestDistance = 1e30;
    int count = int(paletteInfo.x + 0.5);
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

float roundedBoxSdf(vec2 p, vec2 halfSize, float radius) {
    vec2 q = abs(p) - (halfSize - radius);
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

float ellipseSdf(vec2 p, vec2 radii) {
    // iq's ellipse approximation: accurate at the boundary, which is the
    // only place the coverage ramp reads it.
    vec2 t = p / radii;
    float k0 = length(t);
    if (k0 < 1e-5) return -min(radii.x, radii.y);
    float k1 = length(t / radii);
    return k0 * (k0 - 1.0) / max(k1, 1e-6);
}

void main() {
    vec2 p = sampleUV;
    float sd = shape.z < 0.0 ? ellipseSdf(p, shape.xy)
                             : roundedBoxSdf(p, shape.xy, shape.z);
    float aa = max(fwidth(sd), 1e-4);
    float coverage;
    if (shape.w < 0.0) {
        // Soft shadow: a Gaussian falloff (tanh/erf approximation) around
        // the shape edge. The CPU expands the quad by ~3 blur radii, where
        // the falloff has faded to invisibility.
        float blur = max(-shape.w, aa);
        coverage = 0.5 * (1.0 - tanh(sd / (blur * 1.15)));
    } else if (shape.w > 0.0) {
        float d = abs(sd) - shape.w;
        coverage = smooth01(clamp(0.5 - d / aa, 0.0, 1.0));
    } else {
        coverage = smooth01(clamp(0.5 - sd / aa, 0.0, 1.0));
    }
    outputColor = enforcePalette(texture(image, vec2(0.5)) * color * coverage);
}
