// Plane-sweep stereo over a parallax capture (Android stereo.comp): for each pixel of the centre
// frame, distances (even in 1/distance) are tried; at each, the pixel's 5x5 patch is looked for in
// the left and right frames where that distance would put it and scored by normalised
// cross-correlation. The better of the two views counts (at a foreground edge one side sees round
// it), the best distance wins, refined between its neighbours. Out: (1/distance, best cost, how
// unique, patch contrast). Images and intrinsics in the sensor frame, x right, y down; the camera
// looks down -z (ARKit's camera space, as ARCore's).
#include <metal_stdlib>
using namespace metal;

struct StereoParams { float4x4 tl; float4x4 tr; float4 k; float2 inv; int planes; int pad; };
constexpr sampler bil(filter::linear, address::clamp_to_edge);

inline float2 project(float4x4 T, float3 X, float2 size, float4 k) {
    float4 P = T * float4(X, 1.0);
    float d = max(-P.z, 1e-4);
    return float2(k.z + k.x * P.x / d, k.w - k.y * P.y / d) / size;
}

kernel void stereo_sweep(texture2d<float> C [[texture(0)]], texture2d<float> L [[texture(1)]], texture2d<float> R [[texture(2)]],
                         texture2d<float, access::write> out [[texture(3)]], constant StereoParams& P [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid);
    int2 sz = int2(out.get_width(), out.get_height());
    if (p.x >= sz.x || p.y >= sz.y) return;
    float2 size = float2(sz);
    float c[25]; float m = 0.0;
    for (int j = 0; j < 5; j++) for (int i = 0; i < 5; i++) {
        float v = C.read(uint2(clamp(p + int2(i - 2, j - 2), int2(0), sz - 1))).r;
        c[j * 5 + i] = v; m += v;
    }
    m /= 25.0;
    float sc = 0.0;
    for (int k = 0; k < 25; k++) { c[k] -= m; sc += c[k] * c[k]; }
    float contrast = sqrt(sc / 25.0);
    if (contrast < 0.008) { out.write(float4(0.0, 2.0, 1.0, contrast), gid); return; }
    float2 pc = float2(p) + 0.5;
    float2 ray = float2((pc.x - P.k.z) / P.k.x, -(pc.y - P.k.w) / P.k.y);
    float best = 9.0, second = 9.0, prevCost = 9.0, bestPrev = 9.0, bestNext = 9.0;
    int bi = -1; bool wantNext = false;
    for (int i = 0; i < P.planes; i++) {
        float inv = mix(P.inv.x, P.inv.y, float(i) / float(P.planes - 1));
        float z = 1.0 / inv;
        float3 X = float3(ray * z, -z);
        float cost = 9.0;
        for (int v = 0; v < 2; v++) {
            float2 q = v == 0 ? project(P.tl, X, size, P.k) : project(P.tr, X, size, P.k);
            if (any(q < float2(0.0)) || any(q > float2(1.0))) continue;
            float s[25]; float ms = 0.0;
            for (int j = 0; j < 5; j++) for (int k = 0; k < 5; k++) {
                float2 o = float2(float(k - 2), float(j - 2)) / size;
                float val = v == 0 ? L.sample(bil, q + o, level(0.0)).r : R.sample(bil, q + o, level(0.0)).r;
                s[j * 5 + k] = val; ms += val;
            }
            ms /= 25.0;
            float sab = 0.0, sbb = 0.0;
            for (int k = 0; k < 25; k++) { float b = s[k] - ms; sab += c[k] * b; sbb += b * b; }
            cost = min(cost, 1.0 - sab / sqrt(max(sc * sbb, 1e-10)));
        }
        if (wantNext) { bestNext = cost; wantNext = false; }
        if (cost < best) {
            if (bi >= 0 && i - bi > 1) second = min(second, best);
            best = cost; bi = i; bestPrev = prevCost; bestNext = 9.0; wantNext = true;
        } else if (i - bi > 1) second = min(second, cost);
        prevCost = cost;
    }
    if (bi < 0 || best > 2.0) { out.write(float4(0.0, 2.0, 1.0, contrast), gid); return; }
    float off = 0.0;
    if (bestPrev < 8.0 && bestNext < 8.0) {
        float den = bestPrev - 2.0 * best + bestNext;
        if (den > 1e-5) off = clamp(0.5 * (bestPrev - bestNext) / den, -0.5, 0.5);
    }
    float inv = mix(P.inv.x, P.inv.y, (float(bi) + off) / float(P.planes - 1));
    out.write(float4(inv, best, best / max(second, 1e-3), contrast), gid);
}
