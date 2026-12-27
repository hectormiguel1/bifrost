#version 450

layout(location=0) in vec4 bounds;
layout(location=1) in vec4 clip;
layout(location=2) in vec4 color;
layout(location=3) in vec4 border;
layout(location=4) in vec2 shape;
layout(location=5) in vec4 uv;

layout(push_constant) uniform Frame {
    vec2 viewport;
    ivec2 atlas;
    uint srgb;
} frame;

layout(location=0) out vec2 point;
layout(location=1) flat out vec4 rect;
layout(location=2) flat out vec4 mask;
layout(location=3) flat out vec4 fill;
layout(location=4) flat out vec4 edge;
layout(location=5) flat out vec2 style;
layout(location=6) out vec2 texcoord;
layout(location=7) flat out uint glyph;

void main() {
    vec2 unit = vec2(gl_VertexIndex & 1, gl_VertexIndex >> 1);
    point = bounds.xy + unit * bounds.zw;
    rect = bounds;
    mask = clip;
    fill = color;
    edge = border;
    style = shape;
    glyph = uint(any(notEqual(uv, vec4(0))));
    texcoord = mix(uv.xy, uv.zw, unit);
    gl_Position = vec4(point * 2.0 / frame.viewport - 1.0, 0.0, 1.0);
}
