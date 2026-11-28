// A ring's sides out of focus (Android 0.1.18 SIDE_BLUR_AGSL): a blur growing from nothing at the
// middle to maxBlur at the sides, along the ring; the caption strip along the top stays sharp.
#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

[[ stitchable ]] half4 sideBlur(float2 p, SwiftUI::Layer image, float2 size, float maxBlur) {
    float x = abs(p.x - size.x * 0.5) / (size.x * 0.5);
    float s = smoothstep(0.18, 1.0, x);
    float b = maxBlur * s * s * smoothstep(0.20, 0.32, p.y / size.y);
    if (b < 0.3) return image.sample(p);
    half4 acc = half4(0);
    for (int i = -3; i <= 3; i++) {
        float o = float(i) / 3.0 * b;
        acc += image.sample(p + float2(o, o * 0.25)) * half(1.0 - abs(float(i)) * 0.15);
    }
    return acc / 5.2h;
}
