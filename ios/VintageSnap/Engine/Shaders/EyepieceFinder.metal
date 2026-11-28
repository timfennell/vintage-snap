// The finder seen through VC's eyepiece (Android ui/Finder.kt EYEPIECE_AGSL), drawn in Metal:
// the ground glass with a little pincushion, a touch more in red than in blue; round it, in a
// transparent margin composited over the body, the glass's light blooming out (VC's surround())
// and mirrored faintly in the eyepiece's inner walls. The light round the glass is written as
// premultiplied colour with zero alpha, so it adds to the body under it. The bloom reads the
// picture's mip levels, which blur it as the AGSL's blurred copy does.
#include <metal_stdlib>
using namespace metal;

struct VOut { float4 pos [[position]]; float2 uv; };

vertex VOut eyepiece_vertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0, 1);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

struct EyeParams {
    float4 inner;           // the ground glass, px in the drawable (l, t, r, b)
    float2 size;            // the drawable, px
    float k;                // pincushion
    float ca;               // its colour spread
    float wall;             // how deep the eyepiece's walls stand round the glass, px
    float corner;           // the glass's corner radius, px
    float4 warp;            // a shift lens's keystone (shift_uv): (tan ax, cos ax, tan ay, cos ay)
    float2 warpFZ;          // (focal px, zoom); none: warp (0, 1, 0, 1)
    float2 focus;           // a tilt lens's live blur: the focus point (px in the glass)
    float2 dir;             // the way focus changes across the frame (unit)
    float dPerPx;           // dioptres of defocus per pixel along dir (0: no tilt)
    float rPerD;            // blur radius (px) per dioptre at this aperture
    float maxR;
    float halfDof;          // dioptres either side that stay sharp
    float4 uvRect;          // the part of the picture texture the glass shows (origin, size): a live frame's lens crop
    float hasDepth;         // the DOF preview: the live depth map (relative, over the whole frame) blurs each point
    float depthA;           // disparity = depthA + depthB x relative
    float depthB;
    float focusD;           // the focus distance, dioptres
    float2 prismC;          // the split prism's centre (px in the glass); prismR 0: none
    float prismR;           // the split spot's radius (px); the microprism collar out to 1.6 x
    float prismShift;       // how far the halves stand apart (px, signed)
    float prisms;           // the collar's shimmer (px)
    float soft;             // the ground glass's own softness (px): its matte grain scatters the image
    float fxAxes;           // an effect filter (Android 0.1.18): star lines through each point (0: none)
    float fxStar;           // their strength
    float fxSpectral;       // 1: rainbow spikes (a diffractor)
    float fxGlow;           // highlights spread wide
    float fxSoften;         // a little of a small blur mixed in
    float fxVeil;           // fog: a veil of light, contrast down
};
inline half3 hlite(half3 c) { float l = dot(float3(c), float3(0.2126, 0.7152, 0.0722)); return c * half(smoothstep(0.72, 1.0, l)); }

inline float hash21(float2 q) { return fract(sin(dot(q, float2(127.1, 311.7))) * 43758.5453); }
constexpr sampler depthS(filter::linear, address::clamp_to_edge);

// Android common.glsl shift_uv: an output pixel to where it comes from in the picture (uv 0...1).
inline float2 shift_uv(float2 p, float2 size, float4 warp, float2 warpFZ) {
    float2 c = (p - 0.5 * size) / warpFZ.y;
    float d = warpFZ.x;
    float l1 = d / (d - c.y * warp.x);
    c = float2(l1 * c.x, l1 * c.y / warp.y);
    float l2 = d / (d - c.x * warp.z);
    c = float2(l2 * c.x / warp.w, l2 * c.y);
    return (c + 0.5 * size) / size;
}

constexpr sampler tri(filter::linear, mip_filter::linear, address::clamp_to_edge);

// The picture at a point of the glass (px), at a blur radius (px) via its mips, through a shift
// lens's keystone.
inline half3 picW(texture2d<half> t, float2 p, float4 inner, float blurPx, constant EyeParams& P) {
    float2 gs = inner.zw - inner.xy;
    float2 uv = P.uvRect.xy + shift_uv(p - inner.xy, gs, P.warp, P.warpFZ) * P.uvRect.zw;
    float texPerPx = float(t.get_width()) * P.uvRect.z / gs.x;
    float lvl = max(log2(max(blurPx * texPerPx, 1.0)), 0.0);
    return t.sample(tri, uv, level(lvl)).rgb;
}
inline half3 pic(texture2d<half> t, float2 p, float4 inner, float blurPx, float4 uvRect) {
    float2 uv = uvRect.xy + (p - inner.xy) / (inner.zw - inner.xy) * uvRect.zw;
    float texPerPx = float(t.get_width()) * uvRect.z / (inner.z - inner.x);
    float lvl = max(log2(max(blurPx * texPerPx, 1.0)), 0.0);
    return t.sample(tri, uv, level(lvl)).rgb;
}
inline half3 lin(half3 c) { return c * c; }
inline half3 srgb(half3 c) { return sqrt(max(c, half3(0))); }

fragment half4 eyepiece_fragment(VOut in [[stage_in]], texture2d<half> picture [[texture(0)]],
                                 texture2d<float> depth [[texture(1)]],
                                 constant EyeParams& P [[buffer(0)]]) {
    float2 p = in.uv * P.size;
    float4 inner = P.inner;
    float h = inner.w - inner.y;
    float2 outv = max(max(inner.xy - p, p - inner.zw), float2(0));
    float dist = length(outv);
    if (dist <= 0.0) {
        // the rounded corners of the glass
        float2 c0 = clamp(p, inner.xy + P.corner, inner.zw - P.corner);
        if (length(p - c0) > P.corner) return half4(0);
        // the glass: pincushion about its own centre, each channel a touch apart
        float2 c = (inner.xy + inner.zw) * 0.5;
        float R = 0.5 * length(inner.zw - inner.xy);
        float2 d = (p - c) / R;
        float r2 = dot(d, d);
        float2 sr = c + (p - c) * (1.0 - P.k * (1.0 + P.ca * 40.0) * r2);
        float2 sg = c + (p - c) * (1.0 - P.k * r2);
        float2 sb = c + (p - c) * (1.0 - P.k * (1.0 - P.ca * 40.0) * r2);
        // The lens's blur (Android lensBlur): each point by its defocus, from the live depth (the
        // DOF preview held) against the focus distance, and for a tilt lens against its turned
        // plane. Without depth the scene is taken to be at the focus distance: only a tilt blurs.
        float2 glass = p - inner.xy;
        float blurR = P.soft;
        if (P.dPerPx > 0.0 || P.hasDepth > 0.5) {
            float d = P.focusD;
            if (P.hasDepth > 0.5) {
                float2 uv = P.uvRect.xy + glass / (inner.zw - inner.xy) * P.uvRect.zw;
                d = P.depthA + P.depthB * depth.sample(depthS, uv).r;
            }
            float plane = P.focusD + dot(glass - P.focus, P.dir) * P.dPerPx;
            float dofR = min(max(abs(d - plane) - P.halfDof, 0.0) * P.rPerD, P.maxR);
            // the DOF preview leaves the split prism and its collar alone (Android 0.1.19)
            if (P.prismR > 0.0) dofR *= smoothstep(1.55 * P.prismR, 1.8 * P.prismR, length(glass - P.prismC));
            blurR = max(blurR, dofR);
        }
        // The split prism (Android splitPrism): the halves of the centre spot stand apart by the
        // defocus there; round it, a collar of tiny prisms breaks an unsharp picture into a shimmer.
        float2 o = float2(0);
        float shade = 1.0;
        if (P.prismR > 0.0) {
            float2 dc = glass - P.prismC;
            float dist2 = length(dc);
            if (dist2 < P.prismR) {
                blurR = P.soft;              // the prism's own image: crisp, only the halves apart
                float side = dc.y < 0.0 ? 1.0 : -1.0;
                o = float2(side * P.prismShift, 0.0);
                float line = smoothstep(0.6, 1.4, abs(dc.y));
                float rim = smoothstep(P.prismR, P.prismR - 1.5, dist2);
                shade = (0.82 + 0.18 * line) * (0.85 + 0.15 * rim);
            } else if (dist2 < P.prismR * 1.6) {
                float cell = max(P.prismR * 0.09, 2.0);
                float2 q = floor(dc / cell);
                float edge = smoothstep(P.prismR * 1.6, P.prismR * 1.55, dist2) * smoothstep(P.prismR, P.prismR + 1.5, dist2);
                o = (float2(hash21(q), hash21(q + 17.0)) - 0.5) * 2.0 * P.prisms * edge;
                shade = mix(1.0, 0.92, edge * min(P.prisms, 1.0));
            }
        }
        half3 col = half3(picW(picture, sr + o, inner, blurR, P).r, picW(picture, sg + o, inner, blurR, P).g, picW(picture, sb + o, inner, blurR, P).b);
        // an effect filter seen through the finder (Android 0.1.18): soft and glow, star spikes, fog
        if (P.fxSoften > 0.0 || P.fxGlow > 0.0 || P.fxStar > 0.0 || P.fxVeil > 0.0) {
            float sg2 = min(inner.z - inner.x, inner.w - inner.y);
            if (P.fxSoften > 0.0 || P.fxGlow > 0.0) {
                half3 sm = half3(0), gl = half3(0);
                for (int i = 0; i < 8; i++) {
                    float a = float(i) * 0.785398;
                    float2 dd = float2(cos(a), sin(a));
                    sm += picW(picture, sg + dd * sg2 * 0.006, inner, blurR, P);
                    gl += hlite(picW(picture, sg + dd * sg2 * 0.025, inner, blurR, P)) + hlite(picW(picture, sg + dd * sg2 * 0.05, inner, blurR, P)) * 0.6h;
                }
                col = mix(col, sm / 8.0h, half(P.fxSoften));
                col += gl / 8.0h * half(P.fxGlow * 0.9);
            }
            if (P.fxAxes > 0.0 && P.fxStar > 0.0) {
                half3 st = half3(0);
                int n = int(P.fxAxes + 0.5);
                for (int k = 0; k < 4; k++) {
                    if (k >= n) break;
                    float a = 3.14159 * float(k) / float(n) + 0.35;
                    float2 dd = float2(cos(a), sin(a));
                    for (int j = 1; j <= 7; j++) {
                        float t = float(j) / 7.0, len = sg2 * 0.12 * t;
                        half3 b = hlite(picW(picture, sg + dd * len, inner, blurR, P)) + hlite(picW(picture, sg - dd * len, inner, blurR, P));
                        half3 tint = P.fxSpectral > 0.5 ? half3(0.5 + 0.5 * cos(6.2832 * t), 0.5 + 0.5 * cos(6.2832 * (t + 0.33)), 0.5 + 0.5 * cos(6.2832 * (t + 0.67))) * 1.4h : half3(1.0);
                        st += b * tint * half((1.0 - t) * (1.0 - t));
                    }
                }
                col += st * half(P.fxStar * 0.22);
            }
            if (P.fxVeil > 0.0) {
                half l = dot(col, half3(0.2126, 0.7152, 0.0722));
                col = mix(col, half3(l) * 0.6h + half3(0.32), half(P.fxVeil * 0.55));
            }
        }
        return half4(col * half(shade), 1.0);
    }
    if (dist > h * 0.3) return half4(0);
    // The loupe's bloom round the glass (Android 0.1.15 GLOW_AGSL): the light just inside the
    // nearest edge, gathered along it over a span that widens the further out this point is, from
    // two depths inside, squared (bright light carries), as a tight halo and a broad glow; the
    // eyepiece's walls mirroring the picture beside them. Subtle. (The picture's blurred mips
    // stand in for Android's small softened copy.)
    float R = h * 0.5;
    float2 e = clamp(p, inner.xy, inner.zw);
    float2 n = normalize(p - e + 1e-3);
    float2 tang = float2(-n.y, n.x);
    float outR = dist / R;
    float spread = (0.08 + outR * 2.2) * R;
    float soft = h * 0.06;                                    // as soft as a 24 x 36 copy, through 8 x 12
    half3 rim = half3(0);
    for (int i = 0; i < 8; i++) {
        float fi = (float(i) + 0.5) / 8.0;
        float depth = (i % 2 == 0) ? 0.03 : 0.08;
        float2 t = e - n * depth * R + tang * (fi * 2.0 - 1.0) * spread;
        rim += lin(pic(picture, clamp(t, inner.xy + 1.0, inner.zw - 1.0), inner, soft, P.uvRect));
    }
    rim /= 8.0;
    float bl = 0.55 * exp(-outR / 0.035) + 0.22 * exp(-outR / 0.16);
    half3 add = rim * half(bl) * half3(1.0, 0.97, 0.92);
    if (dist < P.wall) {
        float2 m = p;
        if (p.x < inner.x) m.x = inner.x + (inner.x - p.x);
        if (p.x > inner.z) m.x = inner.z - (p.x - inner.z);
        if (p.y < inner.y) m.y = inner.y + (inner.y - p.y);
        if (p.y > inner.w) m.y = inner.w - (p.y - inner.w);
        add += lin(pic(picture, clamp(m, inner.xy + 1.0, inner.zw - 1.0), inner, soft, P.uvRect)) * half(0.20 * exp(-dist / (h * 0.045)))
             * half(smoothstep(P.wall, P.wall * 0.6, dist));
    }
    // added light: premultiplied colour, no coverage
    return half4(srgb(add) * 0.32, 0.0);
}
