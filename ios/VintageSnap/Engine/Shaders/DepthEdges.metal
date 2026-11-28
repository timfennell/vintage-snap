// The depth network's disparity to full resolution along the picture's edges
// (Android jbu.comp and refine.comp, ported line for line).
#include "Common.h"

inline float3 percept(float3 lin) { return sqrt(max(lin, 0.0)); }

struct JbuParams {
    float4 warp;            // the same shift-lens warp as linearize
    float2 warpFZ;
    float sigmaRange;
};

// Joint bilateral upsampling: edges taken from the full-resolution picture in colour
// (not just brightness), so the blur boundary follows the subject's outline rather than
// the network's 14-pixel patches. A 6 x 6 window of network pixels; refine then snaps
// what's left to the picture's edges at full resolution.
kernel void jbu(texture2d<float, access::read> dispLo [[texture(0)]],     // R32F
                texture2d<float, access::read> guideLo [[texture(1)]],    // RGBA8: the picture the network saw (sRGB)
                texture2d<float, access::read> src [[texture(2)]],        // RGBA16F: full-resolution linear picture
                texture2d<float, access::write> out [[texture(3)]],       // R32F
                constant JbuParams& P [[buffer(0)]],
                uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid);
    int2 sz = int2(out.get_width(), out.get_height());
    if (p.x >= sz.x || p.y >= sz.y) return;
    int2 lo = int2(dispLo.get_width(), dispLo.get_height());
    float2 fp = shift_uv(float2(p) + 0.5, float2(sz), P.warp, P.warpFZ) * float2(lo) - 0.5;
    int2 b = int2(floor(fp));
    float3 g = percept(src.read(uint2(p)).rgb);
    float acc = 0.0, wsum = 0.0;
    float inv2s = 1.0 / (2.0 * P.sigmaRange * P.sigmaRange);
    for (int y = -2; y <= 3; y++) {
        for (int x = -2; x <= 3; x++) {
            int2 t = clamp(b + int2(x, y), int2(0), lo - 1);
            float2 d = float2(t) - fp;
            float ws = exp(-0.35 * dot(d, d));
            float3 gl = percept(to_lin(guideLo.read(uint2(t)).rgb));
            float3 dc = g - gl;
            float wr = exp(-dot(dc, dc) * inv2s);
            float w = ws * wr + 1e-6 * ws;
            acc += dispLo.read(uint2(t)).r * w;
            wsum += w;
        }
    }
    out.write(float4(acc / wsum), uint2(p));
}

struct RefineParams {
    int step;
    float sigmaRange;
};

// Edge snapping at full resolution: a cross-bilateral (a-trous) pass on the disparity,
// weighted by colour likeness to the centre pixel. Run with step 1, 2, 4: a depth edge
// that still sits a few pixels off the real outline moves onto it, and flat regions
// smooth out without crossing edges.
kernel void refine(texture2d<float, access::read> disp [[texture(0)]],    // R32F
                   texture2d<float, access::read> src [[texture(1)]],     // RGBA16F linear picture
                   texture2d<float, access::write> out [[texture(2)]],
                   constant RefineParams& P [[buffer(0)]],
                   uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid);
    int2 sz = int2(out.get_width(), out.get_height());
    if (p.x >= sz.x || p.y >= sz.y) return;
    float3 g = sqrt(max(src.read(uint2(p)).rgb, 0.0));
    float inv2s = 1.0 / (2.0 * P.sigmaRange * P.sigmaRange);
    float acc = 0.0, wsum = 0.0;
    for (int y = -2; y <= 2; y++) {
        for (int x = -2; x <= 2; x++) {
            int2 q = clamp(p + int2(x, y) * P.step, int2(0), sz - 1);
            float3 dc = sqrt(max(src.read(uint2(q)).rgb, 0.0)) - g;
            float w = exp(-dot(dc, dc) * inv2s) * exp(-0.25 * float(x * x + y * y));
            acc += disp.read(uint2(q)).r * w;
            wsum += w;
        }
    }
    out.write(float4(acc / wsum), uint2(p));
}
