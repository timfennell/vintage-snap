// After the lens: the filter in front of it, the linear picture for the DNG, and the film
// print (Android filter.comp, linear.comp, develop.comp: Vintage Click's filter_fx and
// develop_px / film_look), ported line for line.
#include "Common.h"

constexpr sampler bilin(filter::linear, address::clamp_to_edge);

// --- filter: its colour (the TTL meter makes up the light), then its effects ---------------
struct FilterParams {
    float4 colour;          // xyz: transmission / its luminance
    float4 star;            // (points, strength, 1 = grating, angle)
    float4 glow;            // (glow, soften, veil, highlight threshold)
    int2 offset;
};

inline float hashf(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}
inline float3 above(float3 v, float thr) {           // light brighter than thr, keeping its colour
    float l = luma(v);
    return v * (max(l - thr, 0.0) / max(l, 1e-4));
}
inline float3 spectrum(float h) {                    // 0 violet ... 1 red, roughly even in brightness
    float3 c = float3(smoothstep(0.40, 0.85, h) + 0.4 * (1.0 - smoothstep(0.0, 0.12, h)),
                      1.0 - clamp(abs(h - 0.52) * 2.4, 0.0, 1.0),
                      1.0 - smoothstep(0.08, 0.50, h));
    return clamp(c, 0.0, 1.0) * 1.4;
}

inline float3 at(texture2d<float> t, float2 q, float2 inv, float3 colour) {
    return t.sample(bilin, q * inv, level(0.0)).rgb * colour;
}

kernel void lens_filter(texture2d<float> inT [[texture(0)]],
                        texture2d<float, access::write> out [[texture(1)]],
                        constant FilterParams& P [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid) + P.offset;
    int2 sz = int2(out.get_width(), out.get_height());
    if (p.x >= sz.x || p.y >= sz.y) return;
    float2 inv = 1.0 / float2(sz);
    float2 pc = float2(p) + 0.5;
    float3 base = at(inT, pc, inv, P.colour.xyz);
    float3 add = float3(0.0);
    float thr = P.glow.w;
    float H = float(min(sz.x, sz.y));
    float jitter = hashf(pc);
    int points = int(P.star.x);
    if (points > 0) {
        bool spectral = P.star.z > 0.5;
        float L = H * (spectral ? 0.20 : 0.15);
        int lines = max(1, points / 2);
        int n = spectral ? 40 : 20;
        float3 star = float3(0.0);
        for (int j = 0; j < lines; j++) {
            float a = P.star.w + float(j) * PI / float(lines);
            float2 dir = float2(cos(a), sin(a));
            for (int s = 0; s < n; s++) {
                float t = (float(s) + jitter) / float(n);
                float d = L * t * t;
                float w = exp(-3.2 * t) * (2.0 * t / float(n)) * 3.0;
                for (int side = -1; side <= 1; side += 2) {
                    float3 v = above(at(inT, pc - dir * d * float(side), inv, P.colour.xyz), thr);
                    if (max(v.r, max(v.g, v.b)) <= 0.0) continue;
                    if (spectral) {
                        float tc = (float(s) + 0.5) / float(n);
                        star += mix(v * 1.3, luma(v) * spectrum(fract(tc * 2.2)), smoothstep(0.02, 0.10, tc)) * w;
                    } else star += v * w;
                }
            }
        }
        add += star * P.star.y;
    }
    if (P.glow.x > 0.0 || P.glow.y > 0.0 || P.glow.z > 0.0) {
        float rot = jitter * 6.2831853;
        float gthr = thr * 0.45;
        float3 nearS = 0.0, farS = 0.0, nearHi = 0.0, farHi = 0.0;
        for (int k = 0; k < 20; k++) {
            float t = (float(k) + 0.5) / 20.0, a = float(k) * 2.39996323 + rot;
            float3 v = at(inT, pc + float2(cos(a), sin(a)) * t * t * H * 0.02, inv, P.colour.xyz);
            nearS += v; nearHi += above(v, gthr);
        }
        for (int k = 0; k < 28; k++) {
            float t = (float(k) + 0.5) / 28.0, a = float(k) * 2.39996323 + rot;
            float3 v = at(inT, pc + float2(cos(a), sin(a)) * t * t * H * 0.09, inv, P.colour.xyz);
            farS += v; farHi += above(v, gthr);
        }
        nearS /= 20.0; farS /= 28.0; nearHi /= 20.0; farHi /= 28.0;
        add += P.glow.x * (nearHi * 1.2 + farHi * 1.6);
        add += P.glow.y * (nearS - base);
        add += P.glow.z * ((farS - base) * 0.6 + farS * 0.12);
    }
    out.write(float4(max(base + add, 0.0), 1.0), uint2(p));
}

// --- the lens's fall-off and lateral colour (shared by linear and develop) -----------------
struct PrintParams {
    float2 axis;
    float exposure;         // linear gain
    float vignette;         // lens fall-off at the corner (already scaled for the stop)
    float lateralCA;
    float halfDiag;
    uint seed;
};

inline float3 lensFalloff(texture2d<float> inT, int2 p, int2 sz, constant PrintParams& P) {
    float2 pc = float2(p) + 0.5;
    float2 inv = 1.0 / float2(sz);
    float2 q = (pc - P.axis) / P.halfDiag;
    float vig = 1.0 - P.vignette * dot(q, q);
    float3 lin;
    lin.r = inT.sample(bilin, (P.axis + (pc - P.axis) * (1.0 - P.lateralCA)) * inv, level(0.0)).r;
    lin.g = inT.read(uint2(p)).g;
    lin.b = inT.sample(bilin, (P.axis + (pc - P.axis) * (1.0 + P.lateralCA)) * inv, level(0.0)).b;
    return lin * P.exposure * vig;
}

// --- develop: halation and the film stock's look (Vintage Click's film_look) ---------------
inline float fhash(uint2 p, uint s) {
    uint h = (p.x * 0x8da6b343u) ^ (p.y * 0xd8163841u) ^ (s * 0xcb1ab31fu);
    h ^= h >> 13; h *= 0x5bd1e995u; h ^= h >> 15;
    return float(h & 0xffffffu) / 16777215.0;
}
inline float value_noise(float2 p, uint s) {
    float2 i = floor(p), t = fract(p);
    t = t * t * (3.0 - 2.0 * t);
    uint2 a = uint2(int2(i) + 65536);
    float v00 = fhash(a, s), v10 = fhash(a + uint2(1, 0), s);
    float v01 = fhash(a + uint2(0, 1), s), v11 = fhash(a + uint2(1, 1), s);
    return mix(mix(v00, v10, t.x), mix(v01, v11, t.x), t.y);
}

inline float3 film_look(float3 lin, float3 halo, float2 px, uint seed, float lines, constant float4* F) {
    lin += F[6].x * F[6].yzw * halo;
    if (F[7].w > 0.5) {
        // Colour infrared: estimate infrared from colour (leaves glow, sky darkens).
        float lum = luma(lin);
        float leaf = clamp(3.0 * (lin.g - max(lin.r, lin.b)) / max(lin.g, 1e-4), 0.0, 1.0);
        float sky = clamp((lin.b - max(lin.r, lin.g)) / max(lin.b, 1e-4), 0.0, 1.0);
        float reds = clamp((lin.r - max(lin.g, lin.b)) / max(lin.r, 1e-4), 0.0, 1.0);
        float ir = lum * (1.0 + 3.0 * leaf) * (1.0 - 0.75 * sky) + 0.9 * reds * lin.r;
        float3 c = lin - lum;
        float strength = smoothstep(0.06, 0.3, length(c) / max(lum, 1e-4));
        float3 swapped = float3(ir - lum, c.r * strength,
                                c.g * strength - 0.45 * leaf * lin.g + 0.35 * sky * lin.b);
        lin = max(lum + swapped, 0.0) * (1.0 - 0.3 * sky);
    }
    float3 c = float3(dot(F[0].xyz, lin), dot(F[1].xyz, lin), dot(F[2].xyz, lin)) * F[3].xyz;
    bool bw = F[3].w > 0.5;
    if (bw) c = float3(dot(F[4].xyz, c));
    float l = luma(c);
    c = max(l + (c - l) * F[4].w, 0.0);
    // Characteristic curve in stops about mid grey: toe below, shoulder above.
    float3 x = log2(max(c, 1e-6) / 0.18);
    float k = F[5].x * 0.34;
    float3 xs = mix(x * F[7].z, x * F[5].z, step(float3(0.0), x));
    float3 y = 0.5 + 0.5 * tanh(k * xs);
    y = F[5].y + (1.0 - F[5].y) * y;
    // Grain: strongest in the midtones, finer on slower stocks; eased for many-line prints.
    float size = F[7].y * lines / 1080.0;
    float2 g = px / max(size, 0.5);
    float amp = F[5].w * 0.16 * clamp(sqrt(2048.0 / lines), 0.55, 1.0);
    float mono = value_noise(g, seed) + value_noise(g * 2.1 + 17.0, seed + 1u) * 0.5 - 0.75;
    float3 n;
    if (bw) n = float3(mono);
    else {
        float3 chroma = float3(value_noise(g + 31.0, seed + 2u), value_noise(g + 57.0, seed + 3u),
                               value_noise(g + 83.0, seed + 4u)) - 0.5;
        n = mono + 0.15 * chroma;   // dye clouds: mostly luminance, a little colour
    }
    y += amp * n * 4.0 * y * (1.0 - y);
    return clamp(y, 0.0, 1.0);
}

kernel void film_develop(texture2d<float> inT [[texture(0)]],
                         texture2d<float, access::write> out [[texture(1)]],   // the print, display-referred
                         constant PrintParams& P [[buffer(0)]],
                         constant float4* F [[buffer(1)]],                     // FilmStock.packed
                         constant float4* pat [[buffer(2)]],                   // 32 Vogel points for halation
                         uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid);
    int2 sz = int2(out.get_width(), out.get_height());
    if (p.x >= sz.x || p.y >= sz.y) return;
    float2 pc = float2(p) + 0.5;
    float2 inv = 1.0 / float2(sz);
    float3 lin = lensFalloff(inT, p, sz, P);
    float3 halo = float3(0.0);
    if (F[6].x > 0.0) {
        float rad = float(sz.y) * 0.012;
        for (int j = 0; j < 32; j++) {
            float2 o = pat[j].xy * rad;
            halo += max(inT.sample(bilin, (pc + o) * inv, level(0.0)).rgb * P.exposure - 0.9, 0.0);
        }
        halo /= 32.0;
    }
    out.write(float4(film_look(lin, halo, pc, P.seed, float(sz.y), F), 1.0), uint2(p));
}

// The print in high dynamic range, for the DNG beside it (Android 0.1.9 linear.comp): everything
// the film does (its colour response, black-and-white mix, saturation, colour infrared,
// halation, the curve's contrast and its grain) and the lens's fall-off and lateral colour, as
// film_develop does them, but without squeezing the picture into a print's range: the curve's
// mid-tone contrast as a straight line in stops (toe slope below mid grey, shoulder's above),
// so highlights stay recoverable. Scene-linear, linear sRGB primaries, unclipped.
kernel void linear_out(texture2d<float> inT [[texture(0)]],
                       texture2d<float, access::write> out [[texture(1)]],
                       constant PrintParams& P [[buffer(0)]],
                       constant float4* F [[buffer(1)]],                     // FilmStock.packed (as film_develop)
                       constant float4* pat [[buffer(2)]],                   // 32 Vogel points for halation
                       uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid);
    int2 sz = int2(out.get_width(), out.get_height());
    if (p.x >= sz.x || p.y >= sz.y) return;
    float2 pc = float2(p) + 0.5;
    float2 inv = 1.0 / float2(sz);
    float3 lin = lensFalloff(inT, p, sz, P);
    // halation: light past the base bouncing back round bright highlights
    if (F[6].x > 0.0) {
        float3 halo = float3(0.0);
        float rad = float(sz.y) * 0.012;
        for (int j = 0; j < 32; j++) halo += max(inT.sample(bilin, (pc + pat[j].xy * rad) * inv, level(0.0)).rgb * P.exposure - 0.9, 0.0);
        lin += F[6].x * F[6].yzw * (halo / 32.0);
    }
    if (F[7].w > 0.5) {
        // colour infrared, as film_look
        float lum = luma(lin);
        float leaf = clamp(3.0 * (lin.g - max(lin.r, lin.b)) / max(lin.g, 1e-4), 0.0, 1.0);
        float sky = clamp((lin.b - max(lin.r, lin.g)) / max(lin.b, 1e-4), 0.0, 1.0);
        float reds = clamp((lin.r - max(lin.g, lin.b)) / max(lin.r, 1e-4), 0.0, 1.0);
        float ir = lum * (1.0 + 3.0 * leaf) * (1.0 - 0.75 * sky) + 0.9 * reds * lin.r;
        float3 c = lin - lum;
        float strength = smoothstep(0.06, 0.3, length(c) / max(lum, 1e-4));
        float3 swapped = float3(ir - lum, c.r * strength, c.g * strength - 0.45 * leaf * lin.g + 0.35 * sky * lin.b);
        lin = max(lum + swapped, 0.0) * (1.0 - 0.3 * sky);
    }
    // the stock's colour response
    float3 c = float3(dot(F[0].xyz, lin), dot(F[1].xyz, lin), dot(F[2].xyz, lin)) * F[3].xyz;
    bool bw = F[3].w > 0.5;
    if (bw) c = float3(dot(F[4].xyz, c));
    float l = luma(c);
    c = max(l + (c - l) * F[4].w, 0.0);
    // the curve's contrast about mid grey as a straight line in stops: toe's slope below, shoulder's above
    float3 x = log2(max(c, 1e-6) / 0.18);
    float3 xs = mix(x * F[7].z, x * F[5].z, step(float3(0.0), x)) * F[5].x;
    float3 outc = 0.18 * exp2(xs);
    // the fog's lift, in light
    outc += pow(float3(F[5].y), float3(2.2)) * 0.5;
    // grain, in stops: the print's grain amplitude over its curve's slope (2 amp n / k)
    float size = F[7].y * float(sz.y) / 1080.0;
    float2 g = pc / max(size, 0.5);
    float amp = F[5].w * 0.16 * clamp(sqrt(2048.0 / float(sz.y)), 0.55, 1.0);
    float mono = value_noise(g, P.seed) + value_noise(g * 2.1 + 17.0, P.seed + 1u) * 0.5 - 0.75;
    float3 n;
    if (bw) n = float3(mono);
    else {
        float3 chroma = float3(value_noise(g + 31.0, P.seed + 2u), value_noise(g + 57.0, P.seed + 3u),
                               value_noise(g + 83.0, P.seed + 4u)) - 0.5;
        n = mono + 0.15 * chroma;
    }
    float k = max(F[5].x * 0.34, 0.05);
    outc *= exp2(2.0 * amp * n / k);
    out.write(float4(max(outc, 0.0), 1.0), uint2(p));
}
