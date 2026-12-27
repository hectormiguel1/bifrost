#version 450
layout(location=0) in vec3 position;
layout(location=1) in vec3 normal;
layout(push_constant) uniform Transform { vec4 row0; vec4 row1; vec4 row2; vec4 view; } t;
layout(location=0) out vec3 n;
layout(location=1) out vec3 p;
void main() {
    p = vec3(dot(t.row0.xyz, position), dot(t.row1.xyz, position), dot(t.row2.xyz, position));
    n = vec3(dot(t.row0.xyz, normal), dot(t.row1.xyz, normal), dot(t.row2.xyz, normal));
    float z = p.z * 0.42 + 3.2;
    gl_Position = vec4(p.x * 2.25 / t.view.x, -p.y * 2.25, z - 0.15, z);
}
