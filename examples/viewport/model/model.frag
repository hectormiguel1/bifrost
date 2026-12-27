#version 450
layout(location=0) in vec3 n_in;
layout(location=1) in vec3 p;
layout(location=0) out vec4 color;
void main() {
    vec3 n = normalize(n_in);
    float key = clamp(dot(n, normalize(vec3(-0.45, 0.7, -1.0))), 0.0, 1.0);
    float fill = clamp(dot(n, normalize(vec3(0.8, -0.15, -0.7))), 0.0, 1.0);
    float rim = pow(1.0 - clamp(abs(n.z), 0.0, 1.0), 2.5);
    vec3 base = mix(vec3(0.025, 0.17, 0.30), vec3(0.04, 0.64, 0.67), clamp(p.y * 0.5 + 0.5, 0.0, 1.0));
    color = vec4(clamp(base * (0.28 + 0.82 * key) + vec3(0.12, 0.25, 0.47) * fill * 0.38 + vec3(0.08, 0.48, 0.65) * rim * 0.42, 0.0, 1.0), 1.0);
}
