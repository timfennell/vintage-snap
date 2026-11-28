// The light table seen through a loupe from 2x (Android ui/LightTable.kt LOUPE_AGSL): a
// magnifier's pincushion, each colour its own amount, softer toward the rim, falling off inside
// the glass, dark past its edge (the barrel), the lit glass blooming past the rim, a faint glint.
#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

[[ stitchable ]] half4 loupe(float2 p, SwiftUI::Layer image, float2 size, float t) {
    float2 c = size * 0.5;
    float R = mix(length(size) * 0.75, min(size.x, size.y) * 0.52, t);
    float2 d = (p - c) / R;
    float r2 = dot(d, d);
    float r = sqrt(r2);
    // A magnifier's pincushion, each colour its own amount, and softer toward the rim (the
    // glass's field curves). Sixteen samples spread over a small disc and along the spectrum
    // (red pulled in, blue pushed out), each pixel's pattern turned at random, so the fringes
    // and the softness melt into a blur instead of stacking up as copies (Android 0.1.9).
    float k = 0.10 * t, ca = 0.012 * t;
    float blur = t * (0.8 + 5.0 * r2 * r2);
    float jit = fract(52.9829189 * fract(dot(p, float2(0.06711056, 0.00583715))));
    half3 col = half3(0), wsum = half3(0);
    for (int i = 0; i < 16; i++) {
        float fi = (float(i) + 0.5) / 16.0;
        float s = fi * 2.0 - 1.0;                       // -1 red .. +1 blue
        float2 q = c + (p - c) * (1.0 - k * r2 + ca * r2 * s);
        float a = float(i) * 2.39996 + jit * 6.2832;
        float rr = blur * sqrt(fract(fi * 7.0 + jit));
        q += float2(cos(a), sin(a)) * rr;
        half3 w = half3(clamp(1.0 - (s + 1.0) * 0.75, 0.0, 1.0),
                        clamp(1.0 - abs(s) * 1.2, 0.0, 1.0),
                        clamp(1.0 - (1.0 - s) * 0.75, 0.0, 1.0));
        col += image.sample(q).rgb * w;
        wsum += w;
    }
    col /= wsum;
    col *= half(1.0 - 0.35 * t * r2 * r2);
    float outside = smoothstep(0.95, 1.07, r);          // a soft edge: the barrel is out of focus
    col = mix(col, half3(0.02, 0.02, 0.025), half(outside * t));
    if (r > 0.9) {
        float2 dir = d / max(r, 1e-4);
        float2 tang = float2(-dir.y, dir.x);
        float out_ = max(r - 0.985, 0.0);
        // gathered over an arc that widens the further out the light has travelled, from two
        // depths inside the rim, each pixel's samples shifted at random: a soft spread, no rays
        float spread = 0.08 + out_ * 2.2;
        half3 rim = half3(0);
        for (int i = 0; i < 14; i++) {
            float fi = (float(i) + jit) / 14.0;
            float2 q = c + (dir * (0.86 + 0.07 * step(0.5, fract(float(i) * 0.5))) + tang * (fi * 2.0 - 1.0) * spread) * R;
            rim += image.sample(q).rgb;
        }
        rim /= 14.0;
        float bloom = 0.55 * exp(-out_ / 0.035) + 0.22 * exp(-out_ / 0.16);
        col += rim * rim * half3(1.0, 0.97, 0.92) * half(bloom * t * smoothstep(0.9, 0.99, r));
    }
    col += half3(0.10) * half(t * exp(-pow((r - 0.985) / 0.025, 2.0)) * (0.6 - 0.4 * d.y));
    return half4(col, 1.0);
}
