import Foundation

// The lens barrel's engraved scales (Android optics/Lens.kt and ui/CameraScreen.kt).
extension Lens {
    /// The focus ring's scale marks, metres, from the closest focus out (infinity last).
    var focusMarks: [Float] {
        let marks: [Float] = [0.2, 0.25, 0.3, 0.35, 0.45, 0.5, 0.7, 1, 1.5, 2, 3, 5, 10, .infinity]
        return [minFocusM] + marks.filter { $0 > minFocusM * 1.05 }
    }

    /// The focus ring's position (in scale marks) for a distance, interpolating in dioptres.
    func focusPosition(_ m: Float) -> Float {
        let marks = focusMarks
        let d: Float = m.isInfinite ? 0 : 1 / m
        for i in 0..<(marks.count - 1) {
            let d0 = 1 / marks[i], d1 = 1 / marks[i + 1]
            if d <= d0 && d >= d1 { return Float(i) + (d0 - d) / (d0 - d1) }
        }
        return d > 1 / marks[0] ? 0 : Float(marks.count - 1)
    }

    /// The depth-of-field scale: near and far limits (0.03 mm circle) as positions on the focus ring.
    func dofMarks(fNumber n: Float, focusM s: Float) -> [Float] {
        if s.isInfinite || isPinhole { return [] }
        let f = focalMM / 1000
        let h = f * f / (n * 0.00003) + f
        let near = s * (h - f) / (h + s - 2 * f)
        let far: Float = s < h ? s * (h - f) / (h - s) : .infinity
        return [focusPosition(near), focusPosition(far)]
    }
}

// The shutter dial's speeds are VC's own `shutterSpeeds` (Lens.swift).

/// f-numbers as engraved: 1.4, 2, 2.8, 22.
func fLabel(_ n: Float) -> String { n >= 10 || n == n.rounded(.down) ? String(Int(n.rounded())) : String(format: "%.1f", n) }

/// Distances as engraved: 0.45, 0.7, 1, 1.5, 10, ∞.
func mLabel(_ m: Float) -> String {
    if m.isInfinite { return "∞" }
    if m >= 10 { return String(Int(m.rounded())) }
    if m == m.rounded(.down) { return String(Int(m)) }
    func trim(_ s: String) -> String { var t = s; while t.hasSuffix("0") { t.removeLast() }; if t.hasSuffix(".") { t.removeLast() }; return t }
    return m < 1 ? trim(String(format: "%.2f", m)) : trim(String(format: "%.1f", m))
}
