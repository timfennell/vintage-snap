// The RAW developer (Android rawdev.comp, ported line for line): the sensor's 16-bit
// values to an upright, scene-linear picture (linear sRGB primaries, D65). Black and
// white levels, the lens shading map (a phone's RAW isn't corrected for its own
// fall-off), Malvar-He-Cutler gradient-corrected demosaicing, white balance (the
// as-shot neutral), camera -> XYZ (D50) through the forward matrix, XYZ -> linear sRGB.
// One thread per sensor pixel, written where it lands upright.
#include <metal_stdlib>
using namespace metal;

struct RawParams {
    float3x3 camToXyz;      // forward matrix (white-balanced camera -> XYZ D50)
    float4 black;           // black level at the 2 x 2 positions (0,0) (1,0) (0,1) (1,1)
    float4 neutral;         // xyz: the as-shot neutral (camera rgb of white)
    float white;
    int cfa;                // 0 RGGB, 1 GRBG, 2 GBRG, 3 BGGR
    int rotate;             // clockwise degrees to make it upright: 0, 90, 180, 270
    int hasShading;
};

// Stuck and hot photosites, before demosaicing (Android 0.1.6 hotpix.comp): each photosite set
// against its eight nearest of the same colour, two away on the Bayer grid; one standing well
// above even the second-brightest of them is a defect, not detail, and takes their median.
// (Using the second-brightest keeps real edges and small highlights: two bright neighbours vouch
// for one.) Left alone, a hot photosite becomes a coloured cross and blooms into a bokeh disc.
struct HotParams { float black; float white; };

kernel void hotpix(texture2d<ushort, access::read> raw [[texture(0)]],
                   texture2d<ushort, access::write> out [[texture(1)]],
                   constant HotParams& P [[buffer(0)]],
                   uint2 gid [[thread_position_in_grid]]) {
    int2 s = int2(gid);
    int2 sz = int2(raw.get_width(), raw.get_height());
    if (s.x >= sz.x || s.y >= sz.y) return;
    float c = float(raw.read(uint2(s)).r);
    float n[8];
    int k = 0;
    for (int dy = -2; dy <= 2; dy += 2) for (int dx = -2; dx <= 2; dx += 2) {
        if (dx == 0 && dy == 0) continue;
        n[k++] = float(raw.read(uint2(clamp(s + int2(dx, dy), int2(0), sz - 1))).r);
    }
    for (int i = 1; i < 8; i++) { float v = n[i]; int j = i - 1; while (j >= 0 && n[j] > v) { n[j + 1] = n[j]; j--; } n[j + 1] = v; }
    float range = max(P.white - P.black, 1.0);
    float second = n[6] - P.black;
    float median = 0.5 * (n[3] + n[4]);
    bool hot = (c - P.black) > second * 1.5 + 0.03 * range;
    out.write(ushort4(ushort(hot ? median : c), 0, 0, 0), uint2(s));
}

// The colour at a sensor position: 0 R, 1 G on a red row, 2 G on a blue row, 3 B.
static int colourAt(int2 s, int cfa) {
    int i = (s.x & 1) + 2 * (s.y & 1);
    if (cfa == 0) return i == 0 ? 0 : (i == 3 ? 3 : (i == 1 ? 1 : 2));
    if (cfa == 1) return i == 1 ? 0 : (i == 2 ? 3 : (i == 0 ? 1 : 2));
    if (cfa == 2) return i == 2 ? 0 : (i == 1 ? 3 : (i == 3 ? 1 : 2));
    return i == 3 ? 0 : (i == 0 ? 3 : (i == 2 ? 1 : 2));
}

struct Sensor {
    texture2d<ushort, access::read> raw;
    texture2d<float> shading;
    constant RawParams& P;
    int2 sz;

    float v(int2 s) const {
        constexpr sampler lin(filter::linear, address::clamp_to_edge);
        s = clamp(s, int2(0), sz - 1);
        int i = (s.x & 1) + 2 * (s.y & 1);
        float b = P.black[i];
        float x = (float(raw.read(uint2(s)).r) - b) / max(P.white - b, 1.0f);
        if (P.hasShading) x *= shading.sample(lin, (float2(s) + 0.5) / float2(sz))[colourAt(s, P.cfa)];
        return x;
    }
};

kernel void rawdev(texture2d<ushort, access::read> raw [[texture(0)]],
                   texture2d<float> shading [[texture(1)]],
                   texture2d<half, access::write> out [[texture(2)]],
                   constant RawParams& P [[buffer(0)]],
                   uint2 gid [[thread_position_in_grid]]) {
    int2 sz = int2(raw.get_width(), raw.get_height());
    int2 s = int2(gid);
    if (s.x >= sz.x || s.y >= sz.y) return;
    Sensor S { raw, shading, P, sz };
    int c = colourAt(s, P.cfa);
    float C = S.v(s);
    float N = S.v(s + int2(0, -1)), So = S.v(s + int2(0, 1)), E = S.v(s + int2(1, 0)), W = S.v(s + int2(-1, 0));
    float NN = S.v(s + int2(0, -2)), SS = S.v(s + int2(0, 2)), EE = S.v(s + int2(2, 0)), WW = S.v(s + int2(-2, 0));
    float NE = S.v(s + int2(1, -1)), NW = S.v(s + int2(-1, -1)), SE = S.v(s + int2(1, 1)), SW = S.v(s + int2(-1, 1));
    float3 rgb;
    if (c == 0 || c == 3) {
        // at red (or blue): green, and the other of red / blue
        float g = (4.0 * C + 2.0 * (N + So + E + W) - (NN + SS + EE + WW)) / 8.0;
        float o = (6.0 * C + 2.0 * (NE + NW + SE + SW) - 1.5 * (NN + SS + EE + WW)) / 8.0;
        rgb = c == 0 ? float3(C, g, o) : float3(o, g, C);
    } else {
        // at green: the colour beside it in this row, and the one above / below
        float rowC = (5.0 * C + 4.0 * (E + W) - (EE + WW) - (NE + NW + SE + SW) + 0.5 * (NN + SS)) / 8.0;
        float colC = (5.0 * C + 4.0 * (N + So) - (NN + SS) - (NE + NW + SE + SW) + 0.5 * (EE + WW)) / 8.0;
        // green on a red row has red beside it, blue above and below
        rgb = c == 1 ? float3(rowC, C, colC) : float3(colC, C, rowC);
    }
    // Clipped highlights: once a channel reaches the sensor's white, the others can't be
    // trusted against it, and white balance would lift red and blue over the clipped green
    // (a lamp's face turns magenta). Near the clip, each balanced channel is held to the
    // level where the first one clipped: blown highlights go white, as on film.
    float rawMax = max(rgb.r, max(rgb.g, rgb.b));
    float3 nb = max(P.neutral.xyz, float3(1e-4));
    rgb = max(rgb, 0.0) / nb;                                    // white balance
    float clipAt = 1.0 / max(nb.r, max(nb.g, nb.b));
    rgb = mix(rgb, min(rgb, float3(clipAt)), smoothstep(0.88, 0.99, rawMax));
    float3 xyz = P.camToXyz * rgb;
    const float3x3 XYZ_TO_SRGB_D50 = float3x3(                   // Bradford-adapted D50 -> linear sRGB (columns)
        float3(3.1338561, -0.9787684, 0.0719453),
        float3(-1.6168667, 1.9161415, -0.2289914),
        float3(-0.4906146, 0.0334540, 1.4052427));
    float3 lin = max(XYZ_TO_SRGB_D50 * xyz, 0.0);
    int2 o;
    if (P.rotate == 90) o = int2(sz.y - 1 - s.y, s.x);
    else if (P.rotate == 180) o = int2(sz.x - 1 - s.x, sz.y - 1 - s.y);
    else if (P.rotate == 270) o = int2(s.y, sz.x - 1 - s.x);
    else o = s;
    out.write(half4(half3(lin), 1.0h), uint2(o));
}
