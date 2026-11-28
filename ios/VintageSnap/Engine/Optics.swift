import Foundation

/// What the photographer sets for one development (Android engine/LensEngine.kt Look).
struct Look {
    var lens: Lens
    var fNumber: Float
    /// Disparity (the network's, 0...1, near = 1) to dioptres: D = dispA + dispB * disparity.
    var dispA: Float, dispB: Float
    /// Where the lens is focused, dioptres.
    var focusD: Float
    /// A tilt lens: dioptres of focus change at the frame's half-diagonal, across and up.
    var tiltD = SIMD2<Float>(0, 0)
    /// A shift lens: the picture plane turned (radians) about its horizontal and vertical axes.
    var keystone = SIMD2<Float>(0, 0)
    /// The lens's focal length over the frame's long (36 mm) side.
    var viewFocal: Float = 0.68
    var exposure: Float = 1
    var samples = 96
    /// Mip level offset for the gather: 0 for the preview, -1 for a print (finer).
    var levelBias: Float = 0
    /// A JPEG's clipped point lights are restored this much (0 for RAW).
    var pointBoost: Float = 8
    /// Where the frame is in the source texture (uv origin, uv size): the lens's crop.
    var srcRect = SIMD4<Float>(0, 0, 1, 1)
    /// The source is scene-linear (developed from RAW) rather than an sRGB picture.
    var srcLinear = false
    var stock: FilmStock = filmStocks[0]
    var push = 0
    /// Reciprocity failure, stops (the film answers less past 1/4 s): changes its look too.
    var reciprocity: Float = 0
    var filter: LensFilter = lensFilters[0]
    /// Flare from the lights found in the picture; `flareGain` restores clipped JPEG light (RAW 1).
    var flare = true
    var flareGain: Float = 3
    /// The scene's key: the geometric mean of its brightness, in the print's exposure (lights are judged against it).
    var sceneKey: Float = 0.12
    /// A tilt lens's tilt, degrees (a whacked lens's leak opens on the side it's rocked away from).
    var tiltDeg = SIMD2<Float>(0, 0)

    var focusM: Float { 1 / max(focusD, 1e-3) }
}

enum Optics {
    /// The gather pattern: `n` points of equal area in rings over the unit disc, the outer ring
    /// on the rim, pushed out to the blades' polygon (Android Optics.gatherPattern).
    static func gatherPattern(_ n: Int, lens: Lens) -> [SIMD4<Float>] {
        let rings = max(1, Int((Float(n) / .pi).squareRoot().rounded()))
        let radii = (0..<rings).map { (Float($0) + 0.5) / Float(rings) }
        let total = radii.reduce(0, +)
        var counts = radii.map { max(1, Int((Float(n) * $0 / total).rounded())) }
        counts[rings - 1] = max(1, counts[rings - 1] + n - counts.reduce(0, +))
        var out: [SIMD4<Float>] = []
        for (i, r) in radii.enumerated() {
            let a0 = Float(i) * 2.39996323
            for j in 0..<counts[i] {
                let a = a0 + 2 * .pi * Float(j) / Float(counts[i])
                var x = r * cos(a), y = r * sin(a)
                if lens.blades >= 3 {
                    let b = Float(lens.blades)
                    let seg = 2 * Float.pi / b
                    let th = atan2(y, x)
                    // Kotlin: ((th - rot) % seg + seg) % seg - seg / 2 (% truncates, as Swift's truncatingRemainder)
                    let aa = ((th - lens.bladeRotation).truncatingRemainder(dividingBy: seg) + seg).truncatingRemainder(dividingBy: seg) - seg / 2
                    let k = cos(Float.pi / b) / cos(aa)
                    x *= k; y *= k
                }
                out.append(SIMD4(x, y, 0, 0))
            }
        }
        while out.count < n { out.append(.zero) }
        return Array(out.prefix(n))
    }

    /// Blur radius in pixels per dioptre of defocus, for a frame `longPx` on its long (36 mm)
    /// side: (f/N) x f_view / s with the lens's pupil (Android Optics.cocRadiusPxPerDioptre).
    static func cocRadiusPxPerDioptre(lens: Lens, fNumber: Float, focusM: Float, longPx: Int, viewFocalMM: Float) -> Float {
        if lens.isPinhole { return 0 }
        let pupil = lens.focalMM / 1000 / fNumber
        let fv = viewFocalMM / 1000
        let s = max(focusM, fv * 1.01)
        let perDioptre = pupil * fv / (1 - fv / s)
        return abs(perDioptre) / 0.036 * Float(longPx) * 0.5
    }

    /// A pinhole's blur radius, px: its spot on 36 mm film, scaled like the lens.
    static func pinholeRadiusPx(lens: Lens, longPx: Int, viewFocalMM: Float) -> Float {
        lens.pinholeSpotMM * (viewFocalMM / lens.focalMM) / 36 * Float(longPx) * 0.5
    }

    /// (tan ax, cos ax, tan ay, cos ay), (focal px, zoom): the keystone warp, zoomed in just
    /// enough that no corner of the print falls outside the picture (Android warpUniforms).
    static func warp(_ look: Look, _ w: Int, _ h: Int) -> (SIMD4<Float>, SIMD2<Float>) {
        let ax = look.keystone.x, ay = look.keystone.y
        let ta = tan(ax), ca = cos(ax), tb = tan(ay), cb = cos(ay)
        let d = look.viewFocal * Float(max(w, h))
        func inside(_ z: Float) -> Bool {
            for (cx0, cy0) in [(-Float(w) / 2, -Float(h) / 2), (Float(w) / 2, -Float(h) / 2), (-Float(w) / 2, Float(h) / 2), (Float(w) / 2, Float(h) / 2)] {
                var cx = cx0 / z, cy = cy0 / z
                let l1 = d / (d - cy * ta); cx *= l1; cy = l1 * cy / ca
                let l2 = d / (d - cx * tb); cx = l2 * cx / cb; cy *= l2
                if abs(cx) > Float(w) / 2 + 0.5 || abs(cy) > Float(h) / 2 + 0.5 { return false }
            }
            return true
        }
        var z: Float = 1
        while !inside(z) && z < 3 { z += 0.01 }
        return (SIMD4(ta, ca, tb, cb), SIMD2(d, z))
    }
}
