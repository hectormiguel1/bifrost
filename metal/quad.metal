#include <metal_stdlib>
using namespace metal;

// Experimental Metal backend shaders.
// The vertex stream is a direct copy of scene.Quad, including unaligned UVs.
struct Quad {
    packed_float4 bounds, clip, color, border;
    packed_float2 shape;
    packed_float4 uv;
    uint image;
};
static_assert(sizeof(Quad) == 92, "scene.Quad stride");

struct Frame {
    float2 viewport;
    int2 atlas;
    uint srgb;
    uint pad;
};
static_assert(sizeof(Frame) == 24, "Frame size");
static_assert(alignof(Frame) == 8, "Frame align");

struct Vertex {
    float4 position [[position]];
    float2 point;
    float2 uv;
    float4 rect [[flat]];
    float4 clip [[flat]];
    float4 fill [[flat]];
    float4 edge [[flat]];
    float2 style [[flat]];
    uint glyph [[flat]];
};

vertex Vertex quad_vertex(uint corner [[vertex_id]], uint index [[instance_id]],
                          const device Quad *quads [[buffer(0)]],
                          constant Frame &frame [[buffer(1)]]) {
    const device Quad &q = quads[index];
    float2 unit = float2(corner & 1u, corner >> 1u);
    float4 rect = float4(q.bounds);
    float4 uv = float4(q.uv);
    Vertex v;
    v.rect = rect;
    v.clip = float4(q.clip);
    v.fill = float4(q.color);
    v.edge = float4(q.border);
    v.style = float2(q.shape);
    v.point = rect.xy + unit * rect.zw;
    v.position = float4(v.point / frame.viewport * float2(2, -2) + float2(-1, 1), 0, 1);
    v.uv = mix(uv.xy, uv.zw, unit);
    v.glyph = uint(any(uv != float4(0)));
    return v;
}

// Match the Vulkan renderer's bilinear sampling of the packed grayscale atlas.
static float coverage(const device uchar *pixels, int2 size, float2 uv) {
    float2 p = uv * float2(size) - 0.5f;
    int2 base = int2(floor(p));
    int2 a = clamp(base, int2(0), size - 1);
    int2 b = clamp(base + 1, int2(0), size - 1);
    float2 t = fract(p);
    const device uchar *top = pixels + a.y * size.x;
    const device uchar *bottom = pixels + b.y * size.x;
    return mix(mix(float(top[a.x]), float(top[b.x]), t.x),
               mix(float(bottom[a.x]), float(bottom[b.x]), t.x), t.y) / 255.0f;
}

static float4 premultiply(float4 c, uint srgb) {
    if (srgb != 0u) {
        c.rgb = select(c.rgb / 12.92f,
                       pow((c.rgb + 0.055f) / 1.055f, float3(2.4f)),
                       c.rgb > float3(0.04045f));
    }
    return float4(c.rgb * c.a, c.a);
}

fragment float4 quad_fragment(Vertex v [[stage_in]], constant Frame &frame [[buffer(0)]],
                              const device uchar *pixels [[buffer(1)]]) {
    float2 extent = v.rect.zw * 0.5f;
    float radius = clamp(v.style.x, 0.0f, min(extent.x, extent.y));
    float2 d = abs(v.point - v.rect.xy - extent) - extent + radius;
    float dist = length(max(d, float2(0))) + min(max(d.x, d.y), 0.0f) - radius;
    float aa = max(fwidth(dist), 0.0001f);
    if (any(v.point < v.clip.xy) || any(v.point >= v.clip.xy + v.clip.zw)) discard_fragment();
    float outer = saturate(0.5f - dist / aa);
    float inner = saturate(0.5f - (dist + v.style.y) / aa);
    if (radius == 0 && v.style.y == 0) outer = inner = 1;
    float4 fill = v.fill;
    if (v.glyph != 0) {
        float ink = coverage(pixels, frame.atlas, v.uv);
        if (frame.srgb != 0u) {
            // Compensate for the uneven weight of dark and light strokes in linear blending.
            float luma = dot(v.fill.rgb, float3(0.2126f, 0.7152f, 0.0722f));
            float weight = mix(0.62f, 1.6f, luma);
            ink /= ink + (1.0f - ink) * weight;
        }
        fill.a *= ink;
    }
    return premultiply(fill, frame.srgb) * inner + premultiply(v.edge, frame.srgb) * (outer - inner);
}

fragment float4 image_fragment(Vertex v [[stage_in]], constant Frame &frame [[buffer(0)]],
                               texture2d<float> source [[texture(0)]]) {
    float2 extent = v.rect.zw * 0.5f;
    float radius = clamp(v.style.x, 0.0f, min(extent.x, extent.y));
    float2 d = abs(v.point - v.rect.xy - extent) - extent + radius;
    float dist = length(max(d, float2(0))) + min(max(d.x, d.y), 0.0f) - radius;
    float aa = max(fwidth(dist), 0.0001f);
    // Derivatives must execute before discard; guard zero point delta.
    float2 dpx = float2(dfdx(v.point.x), dfdy(v.point.y));
    float2 dtc = float2(dfdx(v.uv.x), dfdy(v.uv.y));
    float2 per_unit = float2(dpx.x != 0.0f ? dtc.x / dpx.x : 0.0f,
                             dpx.y != 0.0f ? dtc.y / dpx.y : 0.0f);
    if (any(v.point < v.clip.xy) || any(v.point >= v.clip.xy + v.clip.zw)) discard_fragment();
    float outer = saturate(0.5f - dist / aa);
    float inner = saturate(0.5f - (dist + max(0.0f, v.style.y)) / aa);
    if (radius == 0 && v.style.y <= 0) outer = inner = 1;
    constexpr sampler source_sampler(coord::normalized, address::clamp_to_edge,
                                     filter::linear, mip_filter::none);
    float4 sample_color;
    if (v.style.y < 0.0f) {
        float2 half_texel = 0.5f / float2(source.get_width(0), source.get_height(0));
        float2 step_uv = (-v.style.y) * per_unit * 0.5f;
        float3 rgb_sum = float3(0.0f);
        float a_sum = 0.0f;
        for (int y = -2; y <= 2; y++) {
            float wy = 3.0f - float(abs(y));
            for (int x = -2; x <= 2; x++) {
                float w = wy * (3.0f - float(abs(x)));
                float2 uv = clamp(v.uv + float2(float(x), float(y)) * step_uv,
                                  half_texel, float2(1.0f) - half_texel);
                float4 t = source.sample(source_sampler, uv, level(0.0f));
                float aw = t.a * w;
                rgb_sum += t.rgb * aw;
                a_sum += aw;
            }
        }
        sample_color = float4(a_sum > 0.0f ? rgb_sum / a_sum : float3(0.0f), a_sum / 81.0f);
    } else {
        sample_color = source.sample(source_sampler, v.uv, level(0.0f));
    }
    float4 fill = v.fill * sample_color;
    return premultiply(fill, frame.srgb) * inner + premultiply(v.edge, frame.srgb) * (outer - inner);
}
