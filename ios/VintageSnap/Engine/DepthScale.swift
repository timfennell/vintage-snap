import Foundation

extension DepthMap {
    /// Median disparity in a small window round (fx, fy), fractions of the frame.
    func medianAround(_ fx: Float, _ fy: Float, radius: Float = 0.04) -> Float {
        let cx = Int(fx * Float(width)), cy = Int(fy * Float(height))
        let rx = max(1, Int(radius * Float(width))), ry = max(1, Int(radius * Float(height)))
        var v: [Float] = []
        for y in max(0, cy - ry)..<min(height, cy + ry + 1) {
            for x in max(0, cx - rx)..<min(width, cx + rx + 1) { v.append(data[y * width + x]) }
        }
        if v.isEmpty { return 0.5 }
        v.sort(); return v[v.count / 2]
    }
}

/// A distance measured at a point of the frame: an autofocus lock (dioptres).
struct FocusSample { let fx: Float, fy: Float, dioptres: Float }

/// Scene scale: Depth Anything's relative disparity to dioptres, D = dispA + dispB * rel
/// (Android Developer.develop, the Metric3D branch). Pinned by two anchors:
///  - the focus: what is sharp is at the distance the camera focused at (the autofocus
///    distance at the focus point, when plausible against Metric3D);
///  - the far end: the background's distance from Metric3D.
/// Two or more focus samples at different depths fix scale and shift directly.
/// (The ring-set focus, from the sharpest depth in the picture, comes with the body UI.)
struct DepthScale {
    let dispA: Float, dispB: Float
    let fitA: Float, fitB: Float          // Metric3D's line, before the anchors
    var log: String

    /// Distance (m) of a relative disparity.
    func metres(_ rel: Float) -> Float { 1 / max(dispA + dispB * rel, 1e-3) }

    /// `focusM`: the focus ring set by hand (nil: autofocus on the tapped point); `seen`: the
    /// picture the network saw (to find the sharpest depth for a ring-set focus).
    static func solve(rel dm: DepthMap, metric: DepthMap?, focusX: Float, focusY: Float,
                      cameraFocusD: Float?, focusM: Float? = nil, seen: Picture8? = nil,
                      samples: [FocusSample] = []) -> DepthScale {
        let dTap = dm.medianAround(focusX, focusY)
        let camD = cameraFocusD.flatMap { $0 > 0.05 ? $0 : nil }
        guard let md = metric else {
            // Without Metric3D: disparity ~ 1 / distance, the far end at infinity.
            let b = (camD ?? (1 / 1.5)) / max(dTap, 0.02)
            return DepthScale(dispA: 0, dispB: b, fitA: 0, fitB: b, log: "no metric depth: rel 1 at \(1 / b) m")
        }
        let ab = MetricDepthModel.fit(rel: dm, metric: md)
        let fitB = max(ab.a, 1e-3), fitA = ab.b
        var dispB = fitB, dispA = fitA
        let sorted = dm.data.sorted()
        let dFar = sorted[Int(Double(sorted.count) * 0.05)]
        let farD = max(fitA + fitB * dFar, 1 / 60)
        let fitTap = fitA + fitB * dTap
        var anchor: (Float, Float)?
        var log: String
        if let ring = focusM {
            // The ring set by hand: the sharpest depth in the picture is at the ring's distance,
            // unless that is absurd against Metric3D (5x: nothing is sharp there).
            let ringD: Float = ring.isInfinite ? 0 : 1 / ring
            // (no picture to judge: the scene keeps Metric3D's scale and only the plane moves)
            let sharp = seen.flatMap { Sharpness.peak($0, dm) }
            if let sp = sharp, (ringD / max(fitA + fitB * sp.0, 1e-3)) >= 0.2, (ringD / max(fitA + fitB * sp.0, 1e-3)) <= 5 {
                anchor = (sp.0, ringD)
            }
            log = String(format: "ring anchor: ring %.2f m, sharpest rel %@", ring,
                         sharp.map { String(format: "%.2f (x%.1f over the rest)", $0.0, $0.1) } ?? "none clear")
        } else {
            // Metric3D misjudges very close things (a hand at 0.2 m put at 0.66 m): allow 5x.
            let ok = camD.map { ($0 / max(fitTap, 1e-3)) >= 0.2 && ($0 / max(fitTap, 1e-3)) <= 5 } ?? false
            anchor = (dTap, ok ? camD! : fitTap)
            log = String(format: "AF anchor: tap rel %.2f, camera %@, fit %.2f m", dTap,
                         camD.map { String(format: "%.2f m", 1 / $0) } ?? "-", 1 / max(fitTap, 1e-3))
        }
        let pts = samples.map { (dm.medianAround($0.fx, $0.fy), $0.dioptres) } + (anchor.map { [$0] } ?? [])
        let spread = (pts.map(\.0).max() ?? 0) - (pts.map(\.0).min() ?? 0)
        if pts.count >= 2 && spread > 0.08 {
            let mx = pts.map { Double($0.0) }.reduce(0, +) / Double(pts.count)
            let my = pts.map { Double($0.1) }.reduce(0, +) / Double(pts.count)
            var sxy = 0.0, sxx = 0.0
            for (x, y) in pts { sxy += (Double(x) - mx) * (Double(y) - my); sxx += (Double(x) - mx) * (Double(x) - mx) }
            let b = Float(sxy / max(sxx, 1e-9))
            if b > 0 {
                dispB = b; dispA = Float(my) - b * Float(mx)
                if let a = anchor { dispA = a.1 - dispB * a.0 }   // keep the shutter's focus point on its distance
                log += " · \(pts.count) focus samples"
            }
        } else if let a = anchor, a.0 - dFar > 0.05 {
            dispB = max((a.1 - farD) / (a.0 - dFar), 1e-3)
            dispA = a.1 - dispB * a.0
        } else if let a = anchor {
            dispA = a.1 - dispB * a.0
        }
        // Nothing beyond 60 m.
        let minRel = dm.data.min() ?? 0
        dispA = max(dispA, 1 / 60 - dispB * minRel)
        log += String(format: " · depth scale: rel 1 at %.2f m, rel 0 at %.2f m (fit: %.2f m, %.2f m)",
                      1 / max(dispA + dispB, 1e-3), 1 / max(dispA, 1e-3), 1 / max(fitA + fitB, 1e-3), 1 / max(fitA, 1e-3))
        return DepthScale(dispA: dispA, dispB: dispB, fitA: fitA, fitB: fitB, log: log)
    }
}
