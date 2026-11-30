// Super-resolution from a handheld RAW burst (Android 0.1.25 rawsr.comp, after Wronski et al.,
// "Handheld Multi-Frame Super-Resolution"): instead of demosaicing one frame, every photosite of
// every frame is dropped where it lands on the print's finer grid (each frame shifted by a
// fraction of a photosite by the hand's tremor), each colour gathered with a small Gaussian. The
// shifts fill in what one Bayer frame never saw. A frame's tile weight leaves it out where
// something moved. Then as rawdev: white balance, the clip, camera -> XYZ (D50) -> linear sRGB.
#include <metal_stdlib>
using namespace metal;

struct RawSRParams {
    float3x3 camToXyz;
    float4 black;
    float4 neutral;
    float4 rect;            // what the output covers, upright uv (origin, size)
    float2 tileUv;          // sensor px -> weight uv
    float2 sigma;           // the gather's radius, photosites: green, red / blue
    int2 origin;            // this strip's first output pixel
    float white;
    int n;
    int cfa;
    int rotate;
    int hasShading;
};

static int srColourAt(int2 s, int cfa) {
    int i = (s.x & 1) + 2 * (s.y & 1);
    if (cfa == 0) return i == 0 ? 0 : (i == 3 ? 3 : (i == 1 ? 1 : 2));
    if (cfa == 1) return i == 1 ? 0 : (i == 2 ? 3 : (i == 0 ? 1 : 2));
    if (cfa == 2) return i == 2 ? 0 : (i == 1 ? 3 : (i == 3 ? 1 : 2));
    return i == 3 ? 0 : (i == 0 ? 3 : (i == 2 ? 1 : 2));
}

kernel void rawsr(texture2d_array<ushort, access::read> frames [[texture(0)]],
                  texture2d_array<float> weights [[texture(1)]],
                  texture2d<float> shading [[texture(2)]],
                  texture2d<half, access::write> out [[texture(3)]],
                  constant RawSRParams& P [[buffer(0)]],
                  // frame k's photosite for the first frame's q, L q + t: aff[2k] = L row-major, aff[2k+1].xy = t
                  constant float4* aff [[buffer(1)]],
                  uint2 gid [[thread_position_in_grid]]) {
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    int2 o = int2(gid) + P.origin;
    int2 osz = int2(out.get_width(), out.get_height());
    if (o.x >= osz.x || o.y >= osz.y) return;
    int2 sz = int2(frames.get_width(), frames.get_height());
    bool turned = P.rotate == 90 || P.rotate == 270;
    float2 usz = turned ? float2(sz.y, sz.x) : float2(sz);
    // where this print pixel is, upright, then on the sensor (photosite centres at whole numbers)
    float2 u = (P.rect.xy + (float2(o) + 0.5) / float2(osz) * P.rect.zw) * usz - 0.5;
    float2 q;
    if (P.rotate == 90) q = float2(u.y, float(sz.y) - 1.0 - u.x);
    else if (P.rotate == 180) q = float2(float(sz.x) - 1.0 - u.x, float(sz.y) - 1.0 - u.y);
    else if (P.rotate == 270) q = float2(float(sz.x) - 1.0 - u.y, u.x);
    else q = u;
    float3 acc = 0.0, wsum = 0.0;
    float2 inv2s2 = 1.0 / (2.0 * P.sigma * P.sigma);
    for (int k = 0; k < P.n; k++) {
        float tw = k == 0 ? 1.0 : weights.sample(lin, (q + 0.5) * P.tileUv, uint(k)).r;
        if (tw < 0.02) continue;
        float2 p = k == 0 ? q : float2(dot(aff[2 * k].xy, q), dot(aff[2 * k].zw, q)) + aff[2 * k + 1].xy;
        int2 b = int2(floor(p));
        for (int dy = -1; dy <= 2; dy++) for (int dx = -1; dx <= 2; dx++) {
            int2 s = b + int2(dx, dy);
            if (s.x < 0 || s.y < 0 || s.x >= sz.x || s.y >= sz.y) continue;
            int c = srColourAt(s, P.cfa);
            int ch = c == 0 ? 0 : (c == 3 ? 2 : 1);
            float2 d = float2(s) - p;
            float w = exp(-dot(d, d) * (ch == 1 ? inv2s2.x : inv2s2.y)) * tw;
            int i = (s.x & 1) + 2 * (s.y & 1);
            float bl = P.black[i];
            float v = (float(frames.read(uint2(s), uint(k)).r) - bl) / max(P.white - bl, 1.0);
            if (P.hasShading) v *= shading.sample(lin, (float2(s) + 0.5) / float2(sz))[c];
            if (ch == 0) { acc.r += w * v; wsum.r += w; }
            else if (ch == 1) { acc.g += w * v; wsum.g += w; }
            else { acc.b += w * v; wsum.b += w; }
        }
    }
    float3 rgb = acc / max(wsum, float3(1e-6));
    float rawMax = max(rgb.r, max(rgb.g, rgb.b));
    float3 nb = max(P.neutral.xyz, float3(1e-4));
    rgb = max(rgb, 0.0) / nb;
    float clipAt = 1.0 / max(nb.r, max(nb.g, nb.b));
    rgb = mix(rgb, min(rgb, float3(clipAt)), smoothstep(0.88, 0.99, rawMax));
    float3 xyz = P.camToXyz * rgb;
    const float3x3 XYZ_TO_SRGB_D50 = float3x3(
        float3(3.1338561, -0.9787684, 0.0719453),
        float3(-1.6168667, 1.9161415, -0.2289914),
        float3(-0.4906146, 0.0334540, 1.4052427));
    out.write(half4(half3(max(XYZ_TO_SRGB_D50 * xyz, 0.0)), 1.0h), uint2(o));
}
