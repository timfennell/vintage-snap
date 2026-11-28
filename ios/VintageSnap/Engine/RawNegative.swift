import Foundation
import simd

/// A RAW frame for the developer (Android camera/RawNegative): the sensor's values
/// as little-endian 16-bit (width x height, landscape) and what reading them needs.
/// On the iPhone the same struct is filled from AVCapturePhoto's Bayer buffer and its DNG tags.
struct RawNegative {
    let width: Int, height: Int
    /// Clockwise degrees that make the picture upright: 0, 90, 180, 270.
    let orientation: Int
    let cfa: Int                    // 0 RGGB, 1 GRBG, 2 GBRG, 3 BGGR
    let black: SIMD4<Float>         // at the 2 x 2 positions (0,0) (1,0) (0,1) (1,1)
    let white: Float
    let neutral: SIMD3<Float>       // as-shot neutral: camera rgb of white
    /// White-balanced camera rgb -> XYZ (D50), already mixed for this light.
    let forward: simd_float3x3
    /// Lens shading gains, shadingW x shadingH x 4 (R, G on R rows, G on B rows, B); empty when none.
    let shadingW: Int, shadingH: Int
    let shading: [Float]
    /// The sensor's values, mapped from the file.
    let values: Data

    var uprightSize: (Int, Int) { orientation % 180 == 90 ? (height, width) : (width, height) }

    enum LoadError: Error { case missing(String), short }

    /// Read `<name>.raw16` + `<name>.rawmeta.json` (as written by the Android app).
    static func load(raw16: URL) throws -> RawNegative {
        let metaURL = raw16.deletingPathExtension().appendingPathExtension("rawmeta.json")
        guard let m = try JSONSerialization.jsonObject(with: Data(contentsOf: metaURL)) as? [String: Any]
        else { throw LoadError.missing(metaURL.lastPathComponent) }
        func f(_ k: String) -> Float? { (m[k] as? NSNumber)?.floatValue }
        func i(_ k: String) -> Int? { (m[k] as? NSNumber)?.intValue }
        func arr(_ k: String) -> [Float]? { (m[k] as? [NSNumber])?.map(\.floatValue) }
        func mat(_ k: String) -> simd_float3x3? {
            guard let a = arr(k), a.count == 9 else { return nil }
            return simd_float3x3(rows: [SIMD3(a[0], a[1], a[2]), SIMD3(a[3], a[4], a[5]), SIMD3(a[6], a[7], a[8])])
        }
        guard let w = i("width"), let h = i("height") else { throw LoadError.missing("width/height") }
        let values = try Data(contentsOf: raw16, options: .alwaysMapped)
        guard values.count >= w * h * 2 else { throw LoadError.short }
        let b = arr("black") ?? [64, 64, 64, 64]
        let n = arr("neutral").map { SIMD3($0[0], $0[1], $0[2]) } ?? SIMD3(0.5, 1, 0.6)
        let fm = forwardMatrix(neutral: n, fm1: mat("fm1"), fm2: mat("fm2"), cm1: mat("cm1"), cm2: mat("cm2"),
                               illum1: i("illum1") ?? 17, illum2: i("illum2") ?? 21)
        return RawNegative(width: w, height: h, orientation: i("orientation") ?? 90, cfa: i("cfa") ?? 0,
                           black: SIMD4(b[0], b[1], b[2], b[3]), white: f("white") ?? 1023, neutral: n, forward: fm,
                           shadingW: i("shadingW") ?? 0, shadingH: i("shadingH") ?? 0, shading: arr("shading") ?? [],
                           values: values)
    }

    /// A Bradford chromatic adaptation between two whites (XYZ).
    static func bradford(from w1: SIMD3<Float>, to w2: SIMD3<Float>) -> simd_float3x3 {
        let m = simd_float3x3(rows: [SIMD3(0.8951, 0.2664, -0.1614), SIMD3(-0.7502, 1.7135, 0.0367), SIMD3(0.0389, -0.0685, 1.0296)])
        let a = m * w1, b = m * w2
        return m.inverse * simd_float3x3(diagonal: b / a) * m
    }

    /// The white point (XYZ, Y = 1) of an EXIF light source code.
    static func white(_ code: Int) -> SIMD3<Float> {
        switch code {
        case 17, 3: return SIMD3(1.0985, 1, 0.3558)          // standard light A / tungsten
        case 21, 1, 9: return SIMD3(0.9505, 1, 1.0889)       // D65 / daylight / fine weather
        case 20: return SIMD3(0.9568, 1, 0.9214)             // D55
        default: return SIMD3(0.9642, 1, 0.8251)             // D50
        }
    }

    /// The forward matrix for this light (Android RawDeveloper): between the two
    /// calibrations, by which of their camera-space whites the neutral is nearer (blue / red).
    static func forwardMatrix(neutral: SIMD3<Float>, fm1: simd_float3x3?, fm2: simd_float3x3?,
                              cm1: simd_float3x3?, cm2: simd_float3x3?, illum1: Int, illum2: Int) -> simd_float3x3 {
        let fm2 = fm2 ?? fm1, cm2 = cm2 ?? cm1
        var t: Float = 1
        if let c1 = cm1, let c2 = cm2 {
            func br(_ v: SIMD3<Float>) -> Float { v.z / max(v.x, 1e-4) }
            let n1 = br(c1 * white(illum1)), n2 = br(c2 * white(illum2))
            t = abs(n2 - n1) > 1e-4 ? min(max((br(neutral) - n1) / (n2 - n1), 0), 1) : 1
        }
        if let a = fm1, let b = fm2 { return a + (b - a) * t }
        // No forward matrices (Apple's DNG has only colour matrices): derive one as the DNG spec
        // does, from the colour matrix for this light: camera -> XYZ is its inverse; scaled so the
        // as-shot neutral maps to the light's white, then Bradford-adapted to D50.
        if let c1 = cm1, let c2 = cm2 {
            let cm = c1 + (c2 - c1) * t
            let camToXYZ = cm.inverse
            let wb = camToXYZ * simd_float3x3(diagonal: neutral)          // white-balanced camera -> XYZ (the light's)
            let lightWhite = wb * SIMD3<Float>(1, 1, 1)
            let k = 1 / max(lightWhite.y, 1e-6)
            return bradford(from: lightWhite * k, to: SIMD3(0.9642, 1, 0.8249)) * (wb * k)
        }
        // sRGB D50, a fallback
        return simd_float3x3(rows: [SIMD3(0.4361, 0.3851, 0.1431), SIMD3(0.2225, 0.7169, 0.0606), SIMD3(0.0139, 0.0971, 0.7141)])
    }
}
