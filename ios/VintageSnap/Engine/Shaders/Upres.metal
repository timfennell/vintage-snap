// ML upres (Android 0.1.26 upres_in.comp / upres_out.comp), either side of the model.
#include "Common.h"

struct UpresParams { float4 srcRect; int linear; float exposure; float lod; };

// The model's input: the source's crop at the camera's own detail, as an 8-bit sRGB picture
// (a RAW source at the print's exposure, so the model sees what the print will).
kernel void upres_in(texture2d<float> src [[texture(0)]],
                     texture2d<float, access::write> out [[texture(1)]],
                     constant UpresParams& P [[buffer(0)]],
                     uint2 gid [[thread_position_in_grid]]) {
    constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
    int2 p = int2(gid);
    int2 sz = int2(out.get_width(), out.get_height());
    if (p.x >= sz.x || p.y >= sz.y) return;
    float2 uv = P.srcRect.xy + (float2(p) + 0.5) / float2(sz) * P.srcRect.zw;
    // the source may hold more pixels than this (super-resolution): read at the matching mip
    float2 tsz = float2(src.get_width(), src.get_height()) * P.srcRect.zw;
    float lod = max(0.0, log2(max(tsz.x / float(sz.x), tsz.y / float(sz.y))));
    float3 c = src.sample(s, uv, level(lod)).rgb;
    if (P.linear == 1) c = to_srgb(c * P.exposure);
    out.write(float4(clamp(c, 0.0, 1.0), 1.0), uint2(p));
}

// Back: the model's 4x picture fitted to the print's size, in the source's encoding. For a RAW
// source: back to scene-linear, and where the model's 8-bit input clipped (lamps, sky, speculars),
// the RAW's own values, so the print keeps its highlights.
kernel void upres_out(texture2d<float> ml [[texture(0)]],
                      texture2d<float> src [[texture(1)]],
                      texture2d<half, access::write> out [[texture(2)]],
                      constant UpresParams& P [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
    int2 p = int2(gid);
    int2 sz = int2(out.get_width(), out.get_height());
    if (p.x >= sz.x || p.y >= sz.y) return;
    float2 uv = (float2(p) + 0.5) / float2(sz);
    float3 m = ml.sample(s, uv, level(P.lod)).rgb;
    if (P.linear == 0) { out.write(half4(half3(m), 1.0h), uint2(p)); return; }
    float3 lin = to_lin(m) / max(P.exposure, 1e-6);
    float3 orig = src.sample(s, P.srcRect.xy + uv * P.srcRect.zw, level(0.0)).rgb;
    float clip = smoothstep(0.86, 0.98, max(m.r, max(m.g, m.b)));
    out.write(half4(half3(mix(lin, max(orig, lin), clip)), 1.0h), uint2(p));
}
