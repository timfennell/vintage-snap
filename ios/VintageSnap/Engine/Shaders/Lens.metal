// The lens engine's passes (Android linearize, coc, tiles, dilate, gather, smooth .comp,
// ported line for line). Textures are clamp-to-edge; the work texture is sampled trilinear.
#include "Common.h"

constexpr sampler linClamp(filter::linear, mip_filter::linear, address::clamp_to_edge);

// GLSL mod(): floored, unlike Metal's fmod (truncated) for negative angles.
inline float gmod(float x, float y) { return x - y * floor(x / y); }

// --- linearize: the source picture to scene-linear half floats at the print's size ----------
struct LinearizeParams {
    float4 srcRect;         // where the frame is in the source (uv origin, uv size): the lens's crop
    float4 warp;            // shift lens (shift_uv)
    float2 warpFZ;
    float gain;             // exposure, linear
    float highlight;        // highlight expansion (0 = none)
    int srcLinear;          // 1: the source is scene-linear (developed from RAW), not an sRGB picture
};

kernel void linearize(texture2d<float> src [[texture(0)]],
                      texture2d<float, access::write> out [[texture(1)]],
                      constant LinearizeParams& P [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid);
    int2 sz = int2(out.get_width(), out.get_height());
    if (p.x >= sz.x || p.y >= sz.y) return;
    float2 uv = P.srcRect.xy + shift_uv(float2(p) + 0.5, float2(sz), P.warp, P.warpFZ) * P.srcRect.zw;
    float3 c = src.sample(linClamp, uv, level(0.0)).rgb;
    if (P.srcLinear == 0) c = to_lin(c);
    float m = max(c.r, max(c.g, c.b));
    c *= 1.0 + P.highlight * pow(smoothstep(0.90, 1.0, m), 2.0);
    out.write(float4(c * P.gain, 1.0), uint2(p));
}

// --- coc: signed blur radius from disparity (CameraBody / coc_px) --------------------------
struct CocParams {
    float2 dispToD;         // (a, b): D = a + b * disparity
    float2 tiltD;           // dioptres of focus change at the frame's half-diagonal, x and y
    float2 axis;            // optical axis, px
    float focusD;           // dioptres in focus at the axis
    float cocPerD;          // blur radius px per dioptre
    float maxCoc;           // cap, px
    float baseCoc;          // blur everywhere (a pinhole's spot), px
    float pointBoost;       // JPEG: how much hotter a small clipped light is restored (0 = RAW, none)
    float halfDiag;         // px
};

kernel void coc(texture2d<float, access::read> src [[texture(0)]],      // RGBA16F linear picture
                texture2d<float, access::read> disp [[texture(1)]],     // R32F full-res disparity
                texture2d<float, access::write> out [[texture(2)]],     // rgb, signed coc px
                constant CocParams& P [[buffer(0)]],
                uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid);
    int2 sz = int2(out.get_width(), out.get_height());
    if (p.x >= sz.x || p.y >= sz.y) return;
    float2 q = (float2(p) + 0.5 - P.axis) / P.halfDiag;
    float D = P.dispToD.x + P.dispToD.y * disp.read(uint2(p)).r;
    float c0 = P.cocPerD * (P.focusD + dot(P.tiltD, q) - D);
    c0 = clamp(c0, -P.maxCoc, P.maxCoc);
    c0 = c0 >= 0.0 ? c0 + P.baseCoc : c0 - P.baseCoc;
    float3 c = src.read(uint2(p)).rgb;
    // Point lights: a JPEG clips a lamp's face to white, so its blur comes out a dim smudge.
    // Where a clipped pixel is much brighter than its surroundings (a small light, not a
    // bright wall or window), give it back the energy it had.
    if (P.pointBoost > 0.0) {
        float m = max(c.r, max(c.g, c.b));
        if (m > 0.85) {
            float ring = 0.0;
            for (int k = 0; k < 12; k++) {
                float a = float(k) * 0.5236;
                float r = (k < 6) ? 6.0 : 18.0;
                int2 qq = clamp(p + int2(round(r * float2(cos(a), sin(a)))), int2(0), sz - 1);
                float3 n = src.read(uint2(qq)).rgb;
                ring += max(n.r, max(n.g, n.b));
            }
            ring /= 12.0;
            float small = smoothstep(0.75, 0.25, ring / m);      // 1 = isolated light
            c *= 1.0 + P.pointBoost * small * smoothstep(0.85, 1.0, m);
        }
    }
    out.write(float4(c, c0), uint2(p));
}

// --- tiles: each 16-pixel tile's largest blur (dof_tiles) ----------------------------------
kernel void tiles(texture2d<float, access::read> work [[texture(0)]],
                  texture2d<float, access::write> out [[texture(1)]],
                  uint2 gid [[thread_position_in_grid]]) {
    int2 t = int2(gid);
    int2 tsz = int2(out.get_width(), out.get_height());
    if (t.x >= tsz.x || t.y >= tsz.y) return;
    int2 sz = int2(work.get_width(), work.get_height()) - 1;
    float mx = 0.0;
    for (int y = 0; y < 16; y += 2)
        for (int x = 0; x < 16; x += 2)
            mx = max(mx, abs(work.read(uint2(min(t * 16 + int2(x, y), sz))).a));
    out.write(float4(mx), uint2(t));
}

// --- dilate: the largest blur that can reach each tile, one direction at a time ------------
struct DilateParams { int2 dir; int radius; };

kernel void dilate(texture2d<float, access::read> inT [[texture(0)]],
                   texture2d<float, access::write> out [[texture(1)]],
                   constant DilateParams& P [[buffer(0)]],
                   uint2 gid [[thread_position_in_grid]]) {
    int2 t = int2(gid);
    int2 tsz = int2(out.get_width(), out.get_height());
    if (t.x >= tsz.x || t.y >= tsz.y) return;
    float mx = inT.read(uint2(t)).r;
    for (int k = 1; k <= P.radius; k++) {
        float gap = float(k - 1) * 16.0;
        int2 a = clamp(t + P.dir * k, int2(0), tsz - 1);
        int2 b = clamp(t - P.dir * k, int2(0), tsz - 1);
        float ra = inT.read(uint2(a)).r, rb = inT.read(uint2(b)).r;
        if (ra >= gap) mx = max(mx, ra);
        if (rb >= gap) mx = max(mx, rb);
    }
    out.write(float4(mx), uint2(t));
}

// --- gather: depth of field by gathering, in three layers (see the Android shader's notes) --
struct GatherParams {
    float4 lens;            // (blades, blade rotation, cat's eye, soap bubble)
    float2 lens2;           // (central obstruction, open = N wide open / N)
    float2 axis;
    int2 offset;            // this strip's origin
    int n;
    float maxLevel;
    float levelBias;        // mip level offset (export: -1, finer)
    float halfDiag;
    int hasPlate;
};

inline float shape_norm(float2 l, float2 q, constant GatherParams& P) {
    float r = length(l);
    float n = r;
    if (P.lens.x >= 3.0) {
        float seg = 2.0 * PI / P.lens.x;
        float th = atan2(l.y, l.x) - P.lens.y;
        float a = gmod(th, seg) - seg * 0.5;
        n = r * cos(a) / cos(PI / P.lens.x);
    }
    return max(n, length(l * P.lens2.y + P.lens.z * q));
}

inline float hash12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

kernel void gather(texture2d<float> work [[texture(0)]],                  // rgb + signed coc, mipmapped
                   texture2d<float, access::read> tilesT [[texture(1)]],  // R32F dilated tile reach
                   texture2d<float> plate [[texture(2)]],                 // behind the foreground (rgb; a: trust)
                   texture2d<float, access::write> out [[texture(3)]],
                   constant float4* pat [[buffer(0)]],
                   constant GatherParams& P [[buffer(1)]],
                   uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid) + P.offset;
    int2 sz = int2(out.get_width(), out.get_height());
    if (p.x >= sz.x || p.y >= sz.y) return;
    float2 pc = float2(p) + 0.5;
    float4 c0 = work.read(uint2(p), 0);
    float coc0 = c0.a;
    int2 tsz = int2(tilesT.get_width(), tilesT.get_height());
    float2 tf = pc / 16.0 - 0.5;
    int2 t0 = int2(floor(tf));
    float2 fr = tf - float2(t0);
    float r00 = tilesT.read(uint2(clamp(t0, int2(0), tsz - 1))).r;
    float r10 = tilesT.read(uint2(clamp(t0 + int2(1, 0), int2(0), tsz - 1))).r;
    float r01 = tilesT.read(uint2(clamp(t0 + int2(0, 1), int2(0), tsz - 1))).r;
    float r11 = tilesT.read(uint2(clamp(t0 + int2(1, 1), int2(0), tsz - 1))).r;
    float R = max(abs(coc0), mix(mix(r00, r10, fr.x), mix(r01, r11, fr.x), fr.y));
    if (R < 0.75) { out.write(float4(c0.rgb, 1.0), uint2(p)); return; }

    float area = PI * R * R / float(P.n);
    float lvl = clamp(0.5 * log2(area) + P.levelBias, 0.0, P.maxLevel);
    float2 inv = 1.0 / float2(sz);
    float rot = hash12(pc) * 2.0 * PI;
    float2x2 turn = float2x2(float2(cos(rot), sin(rot)), float2(-sin(rot), cos(rot)));
    float jit = hash12(pc + 17.31);          // radial jitter of the whole pattern

    float r0 = max(abs(coc0), 0.5);
    float tol = max(1.0, 0.15 * abs(coc0));
    float w0 = 1.0 / (PI * r0 * r0);
    float3 nearC = float3(0.0), ownC = c0.rgb * w0, behC = float3(0.0), behAny = float3(0.0);
    float nearW = 0.0, ownW = w0, behW = 0.0, behN = 0.0;
    float nearCov = 0.0, ownCov = area * w0, behCov = 0.0;
    float soapNorm = 1.0 / (1.0 + P.lens.w * 0.25);
    float rings = sqrt(float(P.n) / PI);
    for (int j = 0; j < P.n; j++) {
        float2 u = pat[j].xy;
        float ru = length(u);
        if (ru > 1e-4) u *= clamp(ru + (jit - 0.5) / rings, 0.02, 1.0) / ru;
        float2 v = turn * u * R;
        float2 ps = pc + v;
        float4 c = work.sample(linClamp, ps * inv, level(lvl));
        float cs = c.a;
        float rs = abs(cs);
        int layer = cs < coc0 - tol ? 0 : (cs > coc0 + tol ? 2 : 1);
        if (layer == 2) rs = mix(rs, min(rs, abs(coc0)), smoothstep(0.0, 1.0, cs - coc0));
        rs = max(rs, 0.5);
        float2 l = -v / rs;
        float2 q = (ps - P.axis) / P.halfDiag;
        float cov = clamp((1.0 - shape_norm(l, q, P)) * rs + 0.5, 0.0, 1.0);
        float lr = length(l);
        cov *= clamp((lr - P.lens2.x) * rs + 0.5, 0.0, 1.0);
        float rim = (1.0 + P.lens.w * pow(min(lr, 1.0), 6.0)) * soapNorm;
        float spread = area / (PI * rs * rs);
        float w = cov * rim * spread;
        if (layer == 0) { nearC += c.rgb * w; nearW += w; nearCov += cov * spread; }
        else if (layer == 1) { ownC += c.rgb * w; ownW += w; ownCov += cov * spread; }
        else { behC += c.rgb * w; behW += w; behCov += cov * spread; behAny += c.rgb; behN += 1.0; }
    }
    float3 col = ownC / ownW;
    if (behN > 0.0) {
        float3 beh = behW > 1e-6 ? behC / behW : behAny / behN;
        if (P.hasPlate == 1) {
            float4 pl = plate.sample(linClamp, pc * inv, level(0.0));
            beh = mix(beh, pl.rgb, pl.a);
        }
        col = mix(beh, col, clamp(ownCov, 0.0, 1.0));
    }
    if (nearW > 1e-6) col = mix(col, nearC / nearW, clamp(nearCov, 0.0, 1.0));
    out.write(float4(col, 1.0), uint2(p));
}

// --- smooth: average away the gather's sampling noise inside blurred regions ---------------
kernel void smooth(texture2d<float, access::read> inT [[texture(0)]],    // gathered picture
                   texture2d<float> work [[texture(1)]],                  // rgb + signed coc (level 0)
                   texture2d<float, access::write> out [[texture(2)]],
                   constant int2& offset [[buffer(0)]],
                   uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid) + offset;
    int2 sz = int2(out.get_width(), out.get_height());
    if (p.x >= sz.x || p.y >= sz.y) return;
    float4 c0 = inT.read(uint2(p));
    float coc0 = work.read(uint2(p), 0).a;
    float r = clamp(abs(coc0) * 0.2, 0.0, 4.0);
    if (r < 1.0) { out.write(c0, uint2(p)); return; }
    float3 acc = c0.rgb; float wsum = 1.0;
    for (int k = 0; k < 12; k++) {
        float a = float(k) * 0.5236 + 0.26;
        float rr = (k % 2 == 0) ? r : r * 0.5;
        int2 q = clamp(p + int2(round(rr * float2(cos(a), sin(a)))), int2(0), sz - 1);
        float cq = work.read(uint2(q), 0).a;
        float w = exp(-abs(cq - coc0) / max(1.0, 0.25 * abs(coc0)));
        acc += inT.read(uint2(q)).rgb * w;
        wsum += w;
    }
    out.write(float4(acc / wsum, 1.0), uint2(p));
}
