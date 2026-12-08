#version 450
layout(set=2,binding=0) uniform sampler2D image;
layout(set=3,binding=0,std140) uniform Effect { vec4 factors[4]; };
layout(location=0) in vec2 sampleUV;
layout(location=1) in vec4 color;
layout(location=2) flat in vec4 uvBounds;
layout(location=0) out vec4 outputColor;
void main() {
    outputColor = texture(image, clamp(sampleUV, uvBounds.xy, uvBounds.zw))
        * color * factors[0];
}
