#version 450
layout(location=0) in vec2 position;
layout(location=1) in vec2 uv;
layout(location=2) in vec4 tint;
layout(location=3) in vec4 bounds;
layout(set=1,binding=0,std140) uniform Projection { vec4 scaleOffset; };
layout(location=0) out vec2 sampleUV;
layout(location=1) out vec4 color;
layout(location=2) flat out vec4 uvBounds;
layout(location=3) out vec2 fragPos;
void main() {
    gl_Position = vec4(position * scaleOffset.xy + scaleOffset.zw, 0.0, 1.0);
    sampleUV = uv;
    color = tint;
    uvBounds = bounds;
    fragPos = position;
}
