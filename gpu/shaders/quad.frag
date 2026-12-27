#version 450

layout(location=0) in vec2 point;
layout(location=1) flat in vec4 rect;
layout(location=2) flat in vec4 mask;
layout(location=3) flat in vec4 fill;
layout(location=4) flat in vec4 edge;
layout(location=5) flat in vec2 style;
layout(location=6) in vec2 texcoord;
layout(location=7) flat in uint glyph;
layout(location=0) out vec4 result;

layout(push_constant) uniform Frame {
    vec2 viewport;
    ivec2 atlas;
    uint srgb;
} frame;
#ifdef SAMPLED_IMAGE
layout(set=0, binding=0) uniform sampler2D source_image;
#else
layout(set=0, binding=0, std430) readonly buffer Pixels { uint data[]; };

float alpha_at(ivec2 p) {
    p = clamp(p, ivec2(0), frame.atlas - 1);
    int i = p.y * frame.atlas.x + p.x;
    return float((data[i >> 2] >> (8 * (i & 3))) & 255u) / 255.0;
}

// Packed coverage bytes need no image transition or transfer on a host queue.
float coverage(vec2 uv) {
    vec2 p = uv * vec2(frame.atlas) - 0.5;
    ivec2 a = ivec2(floor(p));
    vec2 t = fract(p);
    return mix(mix(alpha_at(a), alpha_at(a + ivec2(1,0)), t.x),
               mix(alpha_at(a + ivec2(0,1)), alpha_at(a + ivec2(1,1)), t.x), t.y);
}

#endif

vec4 premultiply(vec4 c) {
    if (frame.srgb != 0) {
        c.rgb = mix(c.rgb / 12.92, pow((c.rgb + 0.055) / 1.055, vec3(2.4)),
                    greaterThan(c.rgb, vec3(0.04045)));
    }
    return vec4(c.rgb * c.a, c.a);
}

void main() {
    vec2 half_size = rect.zw * 0.5;
    float radius = clamp(style.x, 0.0, min(half_size.x, half_size.y));
    vec2 d = abs(point - rect.xy - half_size) - half_size + radius;
    float dist = length(max(d, 0.0)) + min(max(d.x,d.y),0.0) - radius;
    float aa = max(fwidth(dist), 0.0001);
#ifdef SAMPLED_IMAGE
    // Derivatives must execute before discard; guard zero point delta.
    vec2 dpx = vec2(dFdx(point.x), dFdy(point.y));
    vec2 dtc = vec2(dFdx(texcoord.x), dFdy(texcoord.y));
    vec2 per_unit = vec2(dpx.x != 0.0 ? dtc.x / dpx.x : 0.0,
                         dpx.y != 0.0 ? dtc.y / dpx.y : 0.0);
#endif
    if (any(lessThan(point, mask.xy)) || any(greaterThanEqual(point, mask.xy + mask.zw))) discard;
    float outer = clamp(0.5 - dist / aa, 0.0, 1.0);
    float inner = clamp(0.5 - (dist + max(0.0,style.y)) / aa, 0.0, 1.0);
    if (radius == 0.0 && style.y <= 0.0) outer = inner = 1.0;
#ifdef SAMPLED_IMAGE
    vec4 sample_color;
    if (style.y < 0.0) {
        vec2 half_texel = 0.5 / vec2(textureSize(source_image, 0));
        vec2 step_uv = (-style.y) * per_unit * 0.5;
        vec3 rgb_sum = vec3(0.0);
        float a_sum = 0.0;
        for (int y = -2; y <= 2; y++) {
            float wy = 3.0 - float(abs(y));
            for (int x = -2; x <= 2; x++) {
                float w = wy * (3.0 - float(abs(x)));
                vec2 uv = clamp(texcoord + vec2(float(x), float(y)) * step_uv,
                                half_texel, 1.0 - half_texel);
                vec4 t = textureLod(source_image, uv, 0.0);
                float aw = t.a * w;
                rgb_sum += t.rgb * aw;
                a_sum += aw;
            }
        }
        sample_color = vec4(a_sum > 0.0 ? rgb_sum / a_sum : vec3(0.0), a_sum / 81.0);
    } else {
        sample_color = textureLod(source_image, texcoord, 0.0);
    }
    vec4 base = fill * sample_color;
#else
    vec4 base = fill;
    if (glyph != 0) {
        float ink = coverage(texcoord);
        if (frame.srgb != 0) {
            // Compensate for the uneven weight of dark and light strokes in linear blending.
            float luma = dot(fill.rgb, vec3(0.2126, 0.7152, 0.0722));
            float weight = mix(0.62, 1.6, luma);
            ink /= ink + (1.0 - ink) * weight;
        }
        base.a *= ink;
    }
#endif
    result = premultiply(base) * inner + premultiply(edge) * (outer - inner);
}
