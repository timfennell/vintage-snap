import Foundation

/// How a phone camera's lens position maps to distance (Android's focus calibration, f40d891 on,
/// as iOS needs it). AVFoundation's lensPosition is unitless (0...1, no calibrated distance, and
/// Apple's own metadata shows it isn't linear in dioptres), so every camera is calibrated by
/// hand: the lens position resting on something far away (infinity), and on one or two targets
/// at tape-measured distances. The fit runs through infinity, a straight line with one target and
/// a curve (quadratic in dioptres) with two. Kept per phone camera, never per simulated lens.
/// No automatic learning from Metric3D: on Android stale autofocus locks poisoned it, and on the
/// iPhone Metric3D is the very thing that misjudges close scenes.
struct FocusCalibration: Codable, Equatable {
    struct Target: Codable, Equatable { var metres: Float; var lens: Float }
    /// The lens position resting at infinity (focused on something past 20 m).
    var infinity: Float?
    var targets: [Target] = []

    /// lensPosition - infinity = k1 D + k2 D^2 (D in dioptres), when there's enough to fit.
    var fit: (k1: Float, k2: Float)? {
        guard let inf = infinity, !targets.isEmpty else { return nil }
        let pts = targets.map { (d: 1 / max($0.metres, 0.01), y: $0.lens - inf) }
        var k1: Float, k2: Float = 0
        if pts.count >= 2 {
            // least squares through the origin: y = k1 d + k2 d^2
            var a = 0.0, b = 0.0, c = 0.0, p = 0.0, q = 0.0
            for (d, y) in pts {
                let d1 = Double(d), d2 = d1 * d1
                a += d1 * d1; b += d1 * d2; c += d2 * d2; p += d1 * Double(y); q += d2 * Double(y)
            }
            let det = a * c - b * b
            if abs(det) < 1e-12 { return nil }
            k1 = Float((p * c - q * b) / det); k2 = Float((a * q - b * p) / det)
            // the lens must move one way only across the range: else fall back to the line
            let dMax = pts.map(\.d).max()! * 1.5
            if (k1 + 2 * k2 * dMax) * k1 <= 0 {
                k2 = 0; k1 = Float(pts.map { Double($0.d * $0.y) }.reduce(0, +) / pts.map { Double($0.d * $0.d) }.reduce(0, +))
            }
        } else {
            k1 = pts[0].y / pts[0].d
        }
        // a lens travelling 0.01 to 2 of its range per dioptre: anything else is a misread target
        guard abs(k1) >= 0.01, abs(k1) <= 2 else { return nil }
        return (k1, k2)
    }

    var isCalibrated: Bool { fit != nil }

    /// Dioptres the lens is focused at, from its position.
    func dioptres(lens r: Float) -> Float? {
        guard let inf = infinity, let (k1, k2) = fit else { return nil }
        let y = r - inf
        if abs(k2) < 1e-6 { return max(y / k1, 0) }
        // k2 D^2 + k1 D - y = 0: the root on the lens's own branch (the one through D = 0 at y = 0)
        let disc = k1 * k1 + 4 * k2 * y
        guard disc >= 0 else { return nil }
        return max((-k1 + (k1 >= 0 ? 1 : -1) * disc.squareRoot()) / (2 * k2), 0)
    }

    /// The lens position that focuses at these dioptres (0: infinity).
    func lens(dioptres d: Float) -> Float? {
        guard let inf = infinity, let (k1, k2) = fit else { return nil }
        return min(max(inf + k1 * d + k2 * d * d, 0), 1)
    }

    /// For the bag's Focus shelf.
    var status: String {
        if isCalibrated { return targets.count >= 2 ? "calibrated by hand (infinity and two targets)" : "calibrated by hand (infinity and one target)" }
        if infinity != nil && !targets.isEmpty { return "readings don't fit a lens: redo" }
        if infinity != nil { return "infinity measured, no target yet" }
        return "not calibrated"
    }

    private static func key(_ camera: String) -> String { "afcal_" + camera }
    static func load(_ camera: String) -> FocusCalibration {
        UserDefaults.standard.data(forKey: key(camera)).flatMap { try? JSONDecoder().decode(FocusCalibration.self, from: $0) } ?? FocusCalibration()
    }
    func save(_ camera: String) {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key(camera)) }
    }

    static func == (a: FocusCalibration, b: FocusCalibration) -> Bool { a.infinity == b.infinity && a.targets == b.targets }
}
