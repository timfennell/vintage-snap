// The finder (milestone 1): the developed, scene-linear frame cropped to the mounted
// lens's 3:2 field, at the metered exposure, sRGB-encoded for the screen. The film
// look and VC's eyepiece (pincushion, bloom, LEDs, meter) replace this in M4-M5.
#include <metal_stdlib>
using namespace metal;

struct VOut { float4 pos [[position]]; float2 uv; };

vertex VOut finder_vertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);          // one triangle over the screen
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0, 1);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

struct FinderParams {
    float2 cropOrigin;      // in the frame's uv
    float2 cropSize;
    float gain;             // exposure: scene-linear multiplier
    int showDepth;          // 1: the depth map (near = white) instead of the picture
    int printed;            // 1: a print, display-referred already
};

static float3 srgbEncode(float3 x) {
    x = clamp(x, 0.0, 1.0);
    return select(1.055 * pow(x, 1.0 / 2.4) - 0.055, 12.92 * x, x <= 0.0031308);
}

fragment float4 finder_fragment(VOut in [[stage_in]], texture2d<float> frame [[texture(0)]],
                                texture2d<float> depth [[texture(1)]],
                                constant FinderParams& P [[buffer(0)]]) {
    constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float2 uv = P.cropOrigin + in.uv * P.cropSize;
    if (P.showDepth) return float4(float3(depth.sample(s, uv).r), 1.0);
    if (P.printed) return float4(frame.sample(s, uv).rgb, 1.0);
    float3 lin = frame.sample(s, uv).rgb * P.gain;
    return float4(srgbEncode(lin), 1.0);
}
