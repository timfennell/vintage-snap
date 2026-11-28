// The finder's meter seen through the eyepiece (Android 0.1.12 EYEPIECE_CA): sharp in the middle
// of the finder, softening toward its corners (a 9-tap golden-angle disc), with a little lateral
// colour growing the same way (red sampled inward, blue outward).
#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// `wobble` (Android 0.1.13, the set-speed index's reflection): the focus wanders along its path.
[[ stitchable ]] half4 meterSoft(float2 p, SwiftUI::Layer image, float2 size, float maxBlur, float maxShift, float wobble) {
    float2 c = size * 0.5;
    float2 d = (p - c) / c;
    float r = length(d);                                   // 0 at the centre, ~1.4 in the corners
    float blur = maxBlur * smoothstep(0.55, 1.35, r);
    blur *= 1.0 + wobble * (0.5 + 0.5 * sin(p.y * 0.021 + 1.3) * sin(p.y * 0.0073 + 0.4));
    float2 dir = d / max(r, 1e-3);
    float2 sh = dir * maxShift * smoothstep(0.3, 1.4, r);
    half4 acc = half4(0);
    for (int i = 0; i < 9; i++) {
        float a = float(i) * 2.39996;
        float rr = (i == 0) ? 0.0 : blur * sqrt(float(i) / 8.0);
        float2 o = float2(cos(a), sin(a)) * rr;
        half4 g = image.sample(p + o);
        half4 rd = image.sample(p + o - sh);
        half4 bl = image.sample(p + o + sh);
        acc += half4(rd.r, g.g, bl.b, max(g.a, max(rd.a, bl.a)));
    }
    return acc / 9.0;
}
