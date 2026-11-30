// Capture sharpening of the print's source, before the lens and the film (Android 0.1.25
// sharpen.comp): an unsharp mask on brightness alone (no colour fringes), in scene-linear light,
// held inside each pixel's neighbours' range (no halos round edges) and eased off in flat, noisy areas.
#include <metal_stdlib>
using namespace metal;

struct SharpenParams { float amount; float radius; };

static float shLuma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

kernel void sharpen(texture2d<float, access::read> src [[texture(0)]],
                    texture2d<half, access::write> out [[texture(1)]],
                    constant SharpenParams& P [[buffer(0)]],
                    uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid);
    int2 sz = int2(out.get_width(), out.get_height());
    if (p.x >= sz.x || p.y >= sz.y) return;
    float3 c = src.read(uint2(p)).rgb;
    float y0 = shLuma(c);
    float sum = 0.0, wsum = 0.0, mn = 1e9, mx = -1e9;
    for (int dy = -2; dy <= 2; dy++) for (int dx = -2; dx <= 2; dx++) {
        int2 q = clamp(p + int2(dx, dy), int2(0), sz - 1);
        float y = shLuma(src.read(uint2(q)).rgb);
        float w = exp(-float(dx * dx + dy * dy) / (2.0 * P.radius * P.radius));
        sum += w * y; wsum += w;
        if (abs(dx) <= 1 && abs(dy) <= 1) { mn = min(mn, y); mx = max(mx, y); }
    }
    float blur = sum / wsum;
    // in a perceptual space, so shadows and highlights are sharpened alike
    float g0 = sqrt(max(y0, 0.0)), gb = sqrt(max(blur, 0.0));
    float detail = g0 - gb;
    float edge = smoothstep(0.004, 0.02, sqrt(max(mx, 0.0)) - sqrt(max(mn, 0.0)));   // flat (noise) areas left alone
    float gs = g0 + P.amount * edge * detail;
    float ys = clamp(gs * gs, mn, mx);
    float3 o = y0 > 1e-6 ? c * (ys / y0) : c;
    out.write(half4(half3(o), 1.0h), uint2(p));
}
