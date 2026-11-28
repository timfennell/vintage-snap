// Shared helpers for the ported shaders (Android assets/shaders/common.glsl).
#pragma once
#include <metal_stdlib>
using namespace metal;

constant float PI = 3.14159265;

inline float lin_to_srgb(float c) { return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1.0 / 2.4) - 0.055; }
inline float3 to_lin(float3 c) {
    c = max(c, 0.0);
    return mix(c / 12.92, pow((c + 0.055) / 1.055, float3(2.4)), step(float3(0.04045), c));
}
inline float3 to_srgb(float3 c) {
    c = clamp(c, 0.0, 1.0);
    return float3(lin_to_srgb(c.r), lin_to_srgb(c.g), lin_to_srgb(c.b));
}
inline float luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

// Shift-lens perspective (a keystone correction): the picture plane turned about its
// horizontal axis (vertical rise / fall) and its vertical axis (sideways shift), seen
// from the camera's focal length. Maps an output pixel to where it comes from in the
// camera's picture, as uv 0...1.
//   warp = (tan ax, cos ax, tan ay, cos ay), warpFZ = (focal length px, zoom)
inline float2 shift_uv(float2 p, float2 size, float4 warp, float2 warpFZ) {
    float2 c = (p - 0.5 * size) / warpFZ.y;
    float d = warpFZ.x;
    float l1 = d / (d - c.y * warp.x);
    c = float2(l1 * c.x, l1 * c.y / warp.y);
    float l2 = d / (d - c.x * warp.z);
    c = float2(l2 * c.x / warp.w, l2 * c.y);
    return (c + 0.5 * size) / size;
}
