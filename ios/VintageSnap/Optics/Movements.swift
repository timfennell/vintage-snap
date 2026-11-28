import Foundation

/// Tilt and shift, as Vintage Click's CameraBody does them, made for a photo (Android engine/Movements.kt).
enum Movements {
    private static let halfDiagonalMM: Float = 21.63

    /// A tilted lens tilts the plane of focus: the image surface leans off the film by
    /// tan(tilt) x the half-diagonal at the corner, and d mm off the film moves focus by d / f^2
    /// dioptres. The focus change at the frame's half-diagonal, (across, down).
    static func tiltDioptres(_ lens: Lens, _ tiltDeg: SIMD2<Float>) -> SIMD2<Float> {
        let f = lens.focalMM / 1000, perMM = 0.001 / (f * f), rad = Float.pi / 180
        return SIMD2(tan(tiltDeg.x * rad) * halfDiagonalMM * perMM, -tan(tiltDeg.y * rad) * halfDiagonalMM * perMM)
    }

    /// A shift lens moves its axis: on a photo, a change of perspective (looking up by
    /// atan(s / f) without tilting the film, so verticals stay parallel). The picture-plane turn
    /// (radians) about the horizontal axis (rise / fall) and the vertical axis (sideways).
    static func keystone(_ lens: Lens, _ shiftMM: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2(atan(shiftMM.y / lens.focalMM), atan(-shiftMM.x / lens.focalMM))
    }
}

extension Lens {
    var tiltRange: Float? { if case .tilt(let d) = movement { return d }; return nil }
    var shiftRange: Float? { if case .shift(let mm) = movement { return mm }; return nil }
}
