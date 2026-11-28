// The camera body's materials (Android 0.1.15 ChassisShaders.kt, AGSL ported to Metal): every
// surface reflects one shared outdoor world (sky and clouds, a tree line, water, grass), tinted by
// the scene the finder sees (sky, horizon, ground) and turned by the phone's tilt: the light
// direction and which way is up. Stainless steel; brass only where enamel wears through.
// SwiftUI fills: each takes the pixel position (points) first; `env` = (light.xy, up.xy).
#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

struct Env { float2 light; float2 up; float3 sky; float3 hor; float3 gnd; };
inline Env makeEnv(float4 e, float3 sky, float3 hor, float3 gnd) { return Env{ e.xy, e.zw, sky, hor, gnd }; }

inline float eHash(float2 q) { return fract(sin(dot(q, float2(127.1, 311.7))) * 43758.5453); }
inline float eNoise(float2 q) {
    float2 i = floor(q); float2 f = fract(q);
    f = f * f * (3.0 - 2.0 * f);
    float a = eHash(i), b = eHash(i + float2(1.0, 0.0)), c = eHash(i + float2(0.0, 1.0)), d = eHash(i + float2(1.0, 1.0));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

// The world the metal mirrors; rougher surfaces see it blurred toward the scene's average.
float3 evalEnvironment(float3 N, float roughness, Env E) {
    float3 R = reflect(float3(0.0, 0.0, -1.0), normalize(N));
    R.xy += E.light * 0.55;
    R = normalize(R);
    // into the world's frame: up is the way gravity says, not the screen's top
    float2 hAx = float2(-E.up.y, E.up.x);
    R.xy = float2(dot(R.xy, hAx), -dot(R.xy, E.up));
    float el = -R.y;
    float az = atan2(R.x, max(R.z, 0.05));
    float detail = (1.0 - smoothstep(0.02, 0.45, roughness)) * 0.35;
    float soft = 0.06 + roughness * 0.5;
    float3 skyCol = mix(float3(0.72, 0.80, 0.90), float3(0.36, 0.52, 0.78), smoothstep(0.0, 0.8, el));
    skyCol = mix(skyCol, E.sky * 1.1, 0.60);
    float cl = 0.7 * eNoise(float2(az * 1.3, el * 2.6 + 1.7)) + 0.3 * eNoise(float2(az * 2.6, el * 5.2 + 4.1));
    float cloud = smoothstep(0.42, 0.85, cl) * smoothstep(0.02, 0.25, el);
    skyCol = mix(skyCol, float3(0.97, 0.96, 0.93), cloud * (0.35 + 0.65 * detail));
    skyCol -= float3(0.08) * smoothstep(0.62, 0.9, cl) * cloud * detail;
    float canopy = 0.04 + 0.09 * eNoise(float2(az * 3.5, 3.1));
    float tree = smoothstep(canopy + soft, canopy - soft, el) * smoothstep(-0.06, 0.0, el + soft * 0.5);
    float3 treeCol = mix(float3(0.08, 0.13, 0.08), E.hor * 0.45, 0.60) * (0.85 + 0.3 * eNoise(float2(az * 8.0, el * 10.0)) * detail);
    float wv = smoothstep(0.0, -soft, el) * smoothstep(-0.34, -0.18, el);
    float ripple = eNoise(float2(az * 2.0, el * 20.0)) * detail;
    float3 waterCol = mix(float3(0.30, 0.42, 0.52), skyCol * 0.85, 0.6) * (0.85 + 0.25 * ripple);
    float gr = eNoise(float2(az * 2.0, el * 3.5));
    float3 grass = mix(float3(0.20, 0.27, 0.12), float3(0.36, 0.30, 0.18), gr);
    grass = mix(grass, E.gnd * 0.8, 0.60);
    float3 env = mix(mix(grass, waterCol, wv), skyCol, smoothstep(-soft, soft, el));
    env = mix(env, treeCol, tree);
    float3 avg = (E.sky + E.hor + E.gnd) / 3.0 * 0.8 + float3(0.06);
    env = mix(env, avg, smoothstep(0.15, 0.6, roughness) * 0.6);
    float3 keyDir = normalize(float3(E.light.x * 1.1, E.light.y * 1.1, 0.65));
    float3 rimDir = normalize(float3(-E.light.x * 0.9, -E.light.y * 0.4, 0.60));
    float specExp = mix(90.0, 3.0, roughness * roughness);
    float specGain = mix(1.30, 0.18, roughness);
    float keySpec = pow(max(dot(R, keyDir), 0.0), specExp);
    float rimSpec = pow(max(dot(R, rimDir), 0.0), specExp * 0.6);
    env += float3(1.0, 0.97, 0.90) * (keySpec * specGain + rimSpec * specGain * 0.40);
    return env;
}
inline float3 toBrass(float3 c) { return c * float3(1.00, 0.81, 0.40); }
inline float3 toMetal(float3 c) { return c * float3(0.86, 0.89, 0.93) + float3(0.015); }   // stainless steel
inline float3 enamel(float3 N, float r, Env E) { float3 e = evalEnvironment(N, r, E); return float3(0.014, 0.015, 0.017) + e * e * 0.18; }
inline half4 out(float3 c, float a) { return half4(half3(c * a), half(a)); }
inline float rrect(float2 p, float2 b, float r) { float2 q = abs(p) - b + r; return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r; }

// A well's floor (Android 0.1.19): black anodised metal, fine grain and faint streaks, a soft sheen
// of the world; `edge` 0 deep in the well .. 1 at its lip.
inline float3 anodised(float2 p, float edge, Env E) {
    float2 q = p * 0.45;
    float grain = eNoise(q * 1.7) * 0.6 + eNoise(q * 4.3) * 0.4;
    float streak = eNoise(float2(q.x * 0.08, q.y * 2.5));
    float3 Nw = normalize(float3((grain - 0.5) * 0.25, (streak - 0.5) * 0.18, 1.0));
    float3 e = evalEnvironment(Nw, 0.45, E);
    return (float3(0.055, 0.056, 0.060) + e * e * 0.16) * (0.70 + 0.60 * grain) * (0.60 + 0.40 * edge) + float3(0.04) * streak * streak;
}


// Brushed matte steel, the deck's top: fine streaks across it, a soft sheen of the world.
[[ stitchable ]] half4 brushedSteel(float2 p, float2 size, float4 e, float3 sky, float3 hor, float3 gnd) {
    Env E = makeEnv(e, sky, hor, gnd);
    float streak = eNoise(float2(p.x * 0.015, p.y * 2.2)) * 0.6 + eNoise(float2(p.x * 0.05, p.y * 5.0)) * 0.4;
    float3 N = normalize(float3(0.0, (streak - 0.5) * 0.10, 1.0));
    float v = p.y / size.y;
    N = normalize(N + float3((p.x / size.x - 0.5) * 0.25, (v - 0.4) * 0.35, 0.0));
    float3 col = toMetal(evalEnvironment(N, 0.75, E)) * 0.30 + float3(0.34, 0.35, 0.36);
    col *= 0.93 + 0.12 * streak;
    col *= 1.0 - 0.25 * smoothstep(0.75, 1.0, v);
    return half4(half3(col), 1.0h);
}

// A mirror stainless soft release: stepped collar, seating groove, convex shoulder, dished centre,
// the threaded cable-release socket.
[[ stitchable ]] half4 softRelease(float2 p, float2 size, float pressed, float4 e, float3 sky, float3 hor, float3 gnd) {
    Env E = makeEnv(e, sky, hor, gnd);
    float2 uv = (p / size) * 2.0 - 1.0;
    float px = 2.0 / min(size.x, size.y);
    float r = length(uv);
    if (r > 1.0 + px) return half4(0.0h);
    float2 dir = uv / max(r, 1e-4);
    // pressed (Android 0.1.16): the collar never moves; the button inside sinks a little toward the
    // front and its groove widens round it
    if (r <= 0.845) {
        float2 ub = (uv - float2(0.0, 0.035 * pressed)) * (1.0 + 0.10 * pressed);
        if (length(ub) > 0.845) return out(toMetal(evalEnvironment(normalize(float3(dir * 0.6, 0.8)), 0.3, E)) * 0.18, 1.0);
        uv = ub; r = length(uv); dir = uv / max(r, 1e-4);
    }
    float3 N = float3(0.0, 0.0, 1.0);
    float rough = 0.03, ao = 1.0;
    if (r > 0.95) { N = normalize(float3(dir * 0.75, 0.66)); rough = 0.06; }
    else if (r > 0.885) { rough = 0.22; }
    else if (r > 0.845) { float t = (r - 0.845) / 0.04; N = normalize(float3(dir * (t - 0.5) * 1.4, 0.8)); ao = 0.25 + 0.5 * abs(t - 0.5) * 2.0; }
    else if (r > 0.66) { float t = (r - 0.66) / 0.185; N = normalize(float3(dir * t * 0.9, 1.0)); }
    else {
        float t = r / 0.66;
        N = normalize(float3(-dir * t * 0.26, 1.0));
        if (r < 0.10) return out(float3(0.02, 0.015, 0.01), 1.0);
        if (r < 0.15) {
            float th = 0.5 + 0.5 * sin(r * 260.0);
            float3 c = toMetal(evalEnvironment(normalize(float3(-dir * 0.6, 0.8)), 0.35, E)) * (0.25 + 0.35 * th);
            return out(c, 1.0);
        }
        if (r < 0.20) { N = normalize(float3(-dir * 0.8, 0.6)); rough = 0.05; }
    }
    float3 col = toMetal(evalEnvironment(N, rough, E)) * ao;
    return out(col, smoothstep(1.0 + px, 1.0 - px, length((p / size) * 2.0 - 1.0)));
}

// The film winder seen from above: a chamfered steel drum, a flat lever bar across it with a small
// engraved circle, the engraved arrow; it turns (angle) as the film winds on.
[[ stitchable ]] half4 filmWinder(float2 p, float2 size, float angle, float4 e, float3 sky, float3 hor, float3 gnd) {
    Env E = makeEnv(e, sky, hor, gnd);
    float2 uv = (p / size) * 2.0 - 1.0;
    float px = 2.0 / min(size.x, size.y);
    float r = length(uv);
    if (r > 1.0 + px) return half4(0.0h);
    float ca = cos(angle), sa = sin(angle);
    float2 q = float2(ca * uv.x - sa * uv.y, sa * uv.x + ca * uv.y);
    float2 dir = uv / max(r, 1e-4);
    float3 N = float3(0.0, 0.0, 1.0);
    float rough = 0.03, ao = 1.0;
    float3 ink = float3(-1.0);
    if (r > 0.80) {
        N = normalize(float3(dir * 0.70, 0.71)); rough = 0.04;
        float k = 0.5 + 0.5 * sin(atan2(q.y, q.x) * 90.0);
        if (r > 0.95) { N = normalize(float3(dir * 0.9 + float2(-dir.y, dir.x) * (k - 0.5) * 0.4, 0.4)); rough = 0.12; }
    } else {
        N = normalize(float3(uv * 0.10, 1.0));
        float barW = 0.27, slotW = barW + 0.035;
        if (abs(q.y) < slotW) {
            if (abs(q.y) < barW) {
                N = float3(0.0, 0.0, 1.0); rough = 0.03;
                if (abs(q.y) > barW - 0.035) {
                    float2 nrm = float2(0.0, sign(q.y) * 0.6);
                    float2 nw = float2(ca * nrm.x + sa * nrm.y, -sa * nrm.x + ca * nrm.y);
                    N = normalize(float3(nw, 0.8));
                }
                float cr = length(q - float2(-0.50, 0.0));
                if (abs(cr - 0.075) < 0.016) ink = float3(0.10, 0.08, 0.05);
            } else { ao = 0.22; }
        }
        float ar = length(q), an = atan2(q.y, q.x);
        if (abs(q.y) > slotW + 0.03) {
            if (abs(ar - 0.58) < 0.035 && an > 0.5 && an < 2.4) ink = float3(0.02);
            float2 h0 = float2(cos(2.4), sin(2.4)) * 0.58;
            float2 dh = q - h0;
            float2 t = float2(-sin(2.4), cos(2.4)), nn = float2(cos(2.4), sin(2.4));
            float u = dot(dh, t), w = abs(dot(dh, nn));
            if (u > 0.0 && u < 0.16 && w < (0.16 - u) * 0.7) ink = float3(0.02);
        }
    }
    float3 col = toMetal(evalEnvironment(N, rough, E)) * ao;
    if (ink.r >= 0.0) col = mix(col, ink + float3(0.03) * evalEnvironment(N, 0.1, E).r, 0.92);
    return out(col, smoothstep(1.0 + px, 1.0 - px, r));
}

// A window of curved glass in a polished steel bezel (round: the frame counter's crystal; pill: the
// ISO drum's): only the bezel and the glass's reflection are painted, the middle left clear; `coat`
// tints the glass's edge with a coated lens's magenta/cyan.
[[ stitchable ]] half4 glassWindow(float2 p, float2 size, float round, float coat, float4 e, float3 sky, float3 hor, float3 gnd) {
    Env E = makeEnv(e, sky, hor, gnd);
    float aspect = size.x / size.y;
    float2 uv = float2((p.x / size.x * 2.0 - 1.0) * aspect, p.y / size.y * 2.0 - 1.0);
    float px = 2.0 / size.y;
    float hx = round > 0.5 ? 0.0 : aspect - 1.0;
    float2 d = uv - float2(clamp(uv.x, -hx, hx), 0.0);
    float r = length(d);
    if (r > 1.0 + px) return half4(0.0h);
    float2 dir = d / max(r, 1e-4);
    if (r > 0.80) {
        float t = (r - 0.80) / 0.20;
        float3 N = normalize(float3(dir * (t - 0.4) * 1.5, 0.7));
        float3 col = toMetal(evalEnvironment(N, 0.04, E)) * ((r < 0.83) ? 0.3 : 1.0);
        return out(col, smoothstep(1.0 + px, 1.0 - px, r));
    }
    float g = r / 0.80;
    float3 N = normalize(float3(d / 0.80 * 0.6, sqrt(max(1.0 - g * g * 0.6, 0.0))));
    float fres = 0.015 + 0.30 * pow(g, 5.0);
    float3 refl = evalEnvironment(N, 0.02, E);
    float sweep = smoothstep(0.06, 0.0, abs(uv.x * 0.7 + uv.y - 0.15 + E.light.x * 0.6)) * 0.18;
    float3 ar = mix(float3(0.55, 0.15, 0.55), float3(0.15, 0.55, 0.60), 0.5 + 0.5 * dir.x) * smoothstep(0.6, 1.0, g) * coat;
    float3 col = refl * (fres + sweep) + ar * 0.22;
    float a = clamp((fres + sweep) * 0.8 + length(ar) * 0.15, 0.0, 1.0);
    return half4(half3(col), half(a));
}

// The waist-level viewer's bezel: a chamfered stainless frame round a rounded opening, the glass
// over the picture faintly reflecting the world. Units: half the height.
[[ stitchable ]] half4 viewerBezel(float2 p, float2 size, float2 open, float frame, float4 e, float3 sky, float3 hor, float3 gnd) {
    Env E = makeEnv(e, sky, hor, gnd);
    float hh = size.y * 0.5;
    float2 uv = (p - size * 0.5) / hh;
    float px = 1.0 / hh;
    float o = rrect(uv, open + frame, 0.22);
    if (o > px) return half4(0.0h);
    float io = rrect(uv, open, 0.14);
    if (io > 0.0) {
        float t = clamp(io / frame, 0.0, 1.0);
        float d = 0.002;
        float2 g = normalize(float2(rrect(uv + float2(d, 0.0), open, 0.14) - rrect(uv - float2(d, 0.0), open, 0.14),
                                    rrect(uv + float2(0.0, d), open, 0.14) - rrect(uv - float2(0.0, d), open, 0.14)) + 1e-6);
        float slope = t < 0.35 ? -(0.35 - t) / 0.35 * 1.1 : (t > 0.75 ? (t - 0.75) / 0.25 * 0.9 : 0.0);
        float3 col = toMetal(evalEnvironment(normalize(float3(g * slope, 0.8)), (t > 0.35 && t < 0.75) ? 0.22 : 0.05, E));
        col *= (t < 0.05) ? 0.35 : 1.0;
        return out(col, smoothstep(px, -px, o));
    }
    float2 q = uv / open;
    float edge = pow(clamp(max(abs(q.x), abs(q.y)), 0.0, 1.0), 6.0);
    float sweep = smoothstep(0.10, 0.0, abs(q.x * 0.6 + q.y * 0.8 - 0.2 + E.light.x * 0.5)) * 0.14;
    float3 refl = evalEnvironment(normalize(float3(q * 0.3, 1.0)), 0.05, E);
    float a = clamp(0.04 + edge * 0.35 + sweep, 0.0, 1.0);
    return half4(half3(refl * a), half(a));
}

// A small polished steel sphere (the DOF button, the parallax slide's ball).
[[ stitchable ]] half4 sphereButton(float2 p, float2 size, float pressed, float4 e, float3 sky, float3 hor, float3 gnd) {
    Env E = makeEnv(e, sky, hor, gnd);
    float2 uv = (p / size) * 2.0 - 1.0;
    float px = 2.0 / min(size.x, size.y);
    float l = length(uv);
    if (l > 1.0 + px) return half4(0.0h);
    float3 N = normalize(float3(uv, sqrt(max(1.0 - l * l, 0.0))));
    return out(toMetal(evalEnvironment(N, 0.03, E)) * (1.0 - 0.15 * pressed), smoothstep(1.0 + px, 1.0 - px, l));
}

// A small lens set flush in the steel (Android 0.1.18): a thin polished bezel, a slightly domed
// clear-green lens with the die glowing inside it (a soft hot core below the surface, colour falling
// off toward the rim), the lens's reflections of the world on top and a crisp glint.
// `amber` 1: an amber lens (the slide's LIDR stop), 0: green.
[[ stitchable ]] half4 flushLED(float2 p, float2 size, float lit, float amber, float4 e, float3 sky, float3 hor, float3 gnd) {
    Env E = makeEnv(e, sky, hor, gnd);
    float2 uv = (p / size) * 2.0 - 1.0;
    float px = 2.0 / min(size.x, size.y);
    float r = length(uv);
    if (r > 1.0 + px) return half4(0.0h);
    float2 dir = uv / max(r, 1e-4);
    float3 col;
    if (r > 0.80) {
        float t = (r - 0.80) / 0.20;
        col = toMetal(evalEnvironment(normalize(float3(dir * (t - 0.5) * 1.2, 0.8)), 0.08, E)) * (r < 0.83 ? 0.25 : 0.9);
    } else {
        float g = r / 0.80;
        float3 N = normalize(float3(uv / 0.80 * 0.5, sqrt(max(1.0 - g * g * 0.5, 0.0))));
        float3 glass = mix(float3(0.035, 0.12, 0.06), float3(0.13, 0.075, 0.02), amber) * (1.0 - 0.4 * g);
        float core = exp(-g * g * 5.0);
        float3 glow = mix(float3(0.10, 0.62, 0.26), float3(0.85, 0.48, 0.08), amber) * (0.35 + 0.65 * core)
                    + mix(float3(0.55, 0.95, 0.65), float3(1.0, 0.85, 0.55), amber) * core * core * 0.35;
        col = mix(glass, glow, lit);
        col += evalEnvironment(N, 0.05, E) * (0.04 + 0.4 * pow(g, 4.0)) * 0.5;
        float3 L = normalize(float3(E.light * 1.1, 0.65));
        col += float3(1.0) * pow(max(dot(reflect(float3(0.0, 0.0, -1.0), N), L), 0.0), 220.0) * 0.6;
    }
    return out(col, smoothstep(1.0 + px, 1.0 - px, r));
}

// A round inset cut into the steel (Android 0.1.19): the slide's slot as a circle, a dark anodised
// well inside a chamfered lip (the DOF button sits in it).
[[ stitchable ]] half4 roundInset(float2 p, float2 size, float4 e, float3 sky, float3 hor, float3 gnd) {
    Env E = makeEnv(e, sky, hor, gnd);
    float2 uv = (p / size) * 2.0 - 1.0;
    float px = 2.0 / min(size.x, size.y);
    float r = length(uv), slot = r - 0.80;
    if (slot > 0.14 + px) return half4(0.0h);
    float3 col; float a = 1.0;
    if (slot > 0.0) {
        float t = slot / 0.14;
        col = toMetal(evalEnvironment(normalize(float3(-(uv / max(r, 1e-4)) * (1.0 - t) * 0.9, 0.6)), 0.10, E));
        a = smoothstep(0.14 + px, 0.14 - px, slot);
    } else {
        col = anodised(p * 3.0, smoothstep(-0.30, 0.0, slot), E);
    }
    return out(col, a);
}

// A slide cut into the steel (drawn vertical: the deck turns it a quarter): a stubby pill slot
// with a chamfered lip and a polished steel ball rolling end to end (knob -1 down .. 1 up).
[[ stitchable ]] half4 slideSwitch(float2 p, float2 size, float knob, float4 e, float3 sky, float3 hor, float3 gnd) {
    Env E = makeEnv(e, sky, hor, gnd);
    float hw = size.x * 0.5;
    float2 uv = (p - size * 0.5) / hw;
    float px = 2.0 / size.x;
    float hh = size.y / size.x;
    float2 b = float2(0.80, hh - 0.08);
    float slot = rrect(uv, b, 0.80);
    if (slot > 0.14 + px) return half4(0.0h);
    float3 col; float a = 1.0;
    if (slot > 0.0) {
        float t = slot / 0.14, d = 0.001;
        float2 g = normalize(float2(rrect(uv + float2(d, 0.0), b, 0.80) - rrect(uv - float2(d, 0.0), b, 0.80),
                                    rrect(uv + float2(0.0, d), b, 0.80) - rrect(uv - float2(0.0, d), b, 0.80)) + 1e-6);
        col = toMetal(evalEnvironment(normalize(float3(-g * (1.0 - t) * 0.9, 0.6)), 0.10, E));
        a = smoothstep(0.14 + px, 0.14 - px, slot);
    } else {
        col = anodised(p * 3.0, smoothstep(-0.30, 0.0, slot), E);   // (Android's pixels: three to a point)
    }
    float travel = hh - 0.08 - 0.80;
    float2 kc = float2(0.0, -knob * travel);
    col *= 1.0 - 0.5 * smoothstep(0.95, 0.55, length(uv - kc + E.light * 0.12)) * step(slot, 0.0);
    float2 kd = (uv - kc) / 0.75;
    float kl = length(kd);
    if (kl < 1.0) {
        float3 N = normalize(float3(kd, sqrt(max(1.0 - kl * kl, 0.0))));
        float k = smoothstep(1.0, 1.0 - px * 3.0 / 0.75, kl);
        col = mix(col, toMetal(evalEnvironment(N, 0.03, E)), k);
        a = max(a, k);
    }
    return out(col, a);
}

// A lens ring (Android 0.1.18): its maker's finish turning (offset) under its figures: 0 glossy
// black enamel, 1 satin silver, 2 antique brass, 3 matte black plastic, 4 zebra; `under` the metal
// under the enamel where it wears (brass, aluminium); in its grip band (knurled) the maker's knurl:
// 1 pyramid studs, 2 straight ribs, 3 rounded scallops, 4 diamond, 5 moulded ribs; wear at the rims
// and the knurl's tips; orange peel, hairlines, a deeper scratch now and then; ridges narrower than
// a few pixels (the cylinder foreshortens) fade to their average shade, so no moire.
[[ stitchable ]] half4 barrelRing(float2 p, float2 size, float offset, float radius, float knurled, float seed,
                                  float finish, float3 underC, float knurlKind, float4 e, float3 sky, float3 hor, float3 gnd) {
    Env E = makeEnv(e, sky, hor, gnd);
    float w = size.x, h = size.y;
    float px = 1.0 / h;
    float v = p.y / h;
    float dx = clamp((p.x - w * 0.5) / radius, -0.999, 0.999);
    float theta = asin(dx);
    float cylFade = cos(theta);
    float arcX = theta * radius + offset;
    // the curve round the lens's axis dominates (Android 0.1.19)
    float3 N = normalize(float3(sin(theta), (v - 0.5) * 0.35, cos(theta)));
    float3 nPlain = N;
    float apexDist = 1.0, grooveAO = 1.0, knPitch = 1000.0;
    if (knurled > 0.5 && v > 0.74 && v < 0.96) {
        float gripV = (v - 0.74) / 0.22;
        float cellSize = (h * 0.22) * 0.5;
        float edge = px / 0.11;
        int kind = int(knurlKind + 0.5);
        knPitch = kind == 1 ? cellSize : kind == 2 ? cellSize * 0.62 : kind == 3 ? cellSize * 1.4 : kind == 4 ? cellSize * 0.80 : cellSize * 0.9;
        if (kind == 1) {
            float row = floor(gripV * 2.0);
            float2 g = float2(arcX / cellSize + 0.5 * row, gripV * 2.0);
            float2 cell = fract(g) - 0.5;
            apexDist = max(abs(cell.x), abs(cell.y)) * 2.0;
            grooveAO = mix(1.0, 0.18, smoothstep(0.78 - edge, 1.0, apexDist));
            float2 facet = (abs(cell.x) > abs(cell.y)) ? float2(sign(cell.x) * 0.95, 0.0) : float2(0.0, sign(cell.y) * 0.95);
            float crease = smoothstep(0.0, edge * 2.0, abs(abs(cell.x) - abs(cell.y)));
            N = normalize(N + float3(facet * crease, 0.0));
        } else if (kind == 2 || kind == 5) {
            float pitch = kind == 2 ? cellSize * 0.62 : cellSize * 0.9;
            float c = fract(arcX / pitch) - 0.5;
            apexDist = abs(c) * 2.0;
            grooveAO = mix(1.0, kind == 2 ? 0.35 : 0.55, smoothstep(0.6, 1.0, apexDist));
            N = normalize(N + float3(sign(c) * smoothstep(0.1, 0.9, apexDist) * 0.8, 0.0, 0.0));
        } else if (kind == 3) {
            float c = fract(arcX / (cellSize * 1.4)) - 0.5;
            apexDist = 1.0 - cos(c * 3.14159);
            grooveAO = mix(1.0, 0.45, smoothstep(0.55, 1.0, abs(c) * 2.0));
            N = normalize(N + float3(sin(c * 6.2832) * 0.7, 0.0, 0.0));
        } else if (kind == 4) {
            float pitch = cellSize * 0.80;
            float2 g = float2((arcX + gripV * h * 0.22) / pitch, (arcX - gripV * h * 0.22) / pitch);
            float2 cell = fract(g) - 0.5;
            apexDist = max(abs(cell.x), abs(cell.y)) * 2.0;
            grooveAO = mix(1.0, 0.35, smoothstep(0.7, 1.0, apexDist));
            N = normalize(N + float3((cell.x + cell.y) * 0.6, (cell.x - cell.y) * 0.6, 0.0));
        }
    }
    float2 sp = float2(arcX, v * h) * 3.0;            // (Android's pixels: three to a point)
    float peel = eNoise(sp * 0.45) - 0.5;
    float hair = eNoise(float2(sp.x * 0.012, sp.y * 1.6)) - 0.5;
    float deep = smoothstep(0.985, 1.0, eNoise(float2(sp.x * 0.004 + seed, sp.y * 0.9)));
    N = normalize(N + float3(peel * 0.018, peel * 0.018 + hair * 0.03, 0.0));
    float knDetail = smoothstep(3.5, 8.0, knPitch * 3.0 * max(cylFade, 0.06));   // (in pixels)
    N = normalize(mix(nPlain, N, knDetail));
    grooveAO = mix(0.70, grooveAO, knDetail);
    apexDist = mix(1.0, apexDist, knDetail);
    float rimWear = smoothstep(0.025, 0.0, v) + smoothstep(0.975, 1.0, v);
    float tipWear = smoothstep(0.42, 0.05, apexDist) * knurled;
    float ax = arcX * 3.0;
    float organic = 0.40 + 0.60 * (0.55 + 0.45 * sin(ax * 0.018 + seed + sin(ax * 0.047)))
                  * (0.7 + 0.3 * fract(sin(dot(floor(float2(ax * 0.08, v * 30.0)), float2(12.9898, 78.233)) + seed) * 43758.5453));
    float wear = clamp((rimWear * 0.85 + tipWear * 0.95) * organic, 0.0, 1.0);
    int fin = int(finish + 0.5);
    float3 under = underC * evalEnvironment(N, mix(0.50, 0.25, smoothstep(0.35, 0.85, wear)), E);
    float3 col;
    if (fin == 1) {
        col = toMetal(evalEnvironment(N, 0.62, E)) * 0.85 + float3(0.06);
        col = mix(col, toMetal(evalEnvironment(N, 0.30, E)), smoothstep(0.35, 0.9, wear) * 0.6);
    } else if (fin == 2) {
        float3 b = toBrass(evalEnvironment(N, 0.60, E)) * 0.85;
        float pat = (1.0 - grooveAO) * 0.6 + 0.25 * eNoise(float2(ax * 0.05, v * 6.0));
        col = mix(b, float3(0.20, 0.17, 0.09), clamp(pat, 0.0, 0.7));
        col = mix(col, toBrass(evalEnvironment(N, 0.30, E)), smoothstep(0.35, 0.9, wear) * 0.7);
    } else if (fin == 3) {
        col = float3(0.022, 0.022, 0.024) + evalEnvironment(N, 0.7, E) * 0.05;
    } else {
        float3 ev = evalEnvironment(N, 0.50, E);
        float3 en = float3(0.014, 0.015, 0.017) + ev * ev * 0.16;
        col = mix(en, under, smoothstep(0.20, 0.48, wear));
        // zebra (Android 0.1.19): a black scale band, a satin silver grip below v 0.70
        if (fin == 4 && v >= 0.70) col = toMetal(evalEnvironment(N, 0.62, E)) * 0.85 + float3(0.05);
    }
    col *= grooveAO * (0.25 + 0.75 * cylFade);
    col += float3(0.05, 0.045, 0.04) * deep * cylFade;
    col *= smoothstep(0.0, px * 2.0, v) * smoothstep(1.0, 1.0 - px * 2.0, v);
    return half4(half3(col), 1.0h);
}
