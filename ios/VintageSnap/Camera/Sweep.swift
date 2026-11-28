import Foundation
#if os(iOS) && !targetEnvironment(macCatalyst)
import CoreMotion
#endif

/// The rangefinder sweep (Android Sweep.kt): after the shot, while the camera is still held as it
/// was, autofocus at a few well-textured points of this very frame and read the lens's distance
/// at each (a calibrated camera's: lensPosition is unitless otherwise); the samples pin the depth
/// map's scale (DepthScale.solve). Kept only if the camera didn't turn meanwhile.
enum Sweep {
    /// Up to `n` well-textured points spread over the lens's crop of the hero JPEG, as fractions of
    /// the crop: a tiny decode, local contrast on a 6 x 6 grid, the best point of each of the busiest
    /// cells, kept apart. Autofocus can't lock on a blank wall, so texture matters more than position.
    static func points(_ jpeg: URL, crop: Float, n: Int = 4) -> [(Float, Float)] {
        guard let full = Picture8.load(jpeg) else { return [] }
        let b = full.scaled(max(full.width / 16, 8), max(full.height / 16, 8))
        let w = b.width, h = b.height
        var l = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) { l[i] = (0.3 * Float(b.rgba[i * 4]) + 0.59 * Float(b.rgba[i * 4 + 1]) + 0.11 * Float(b.rgba[i * 4 + 2])) / 255 }
        let long = Float(max(w, h)) / max(crop, 1), short = long * 2 / 3
        let cw = w >= h ? long : short, ch = w >= h ? short : long
        let x0 = (Float(w) - cw) / 2, y0 = (Float(h) - ch) / 2
        var cands: [(fx: Float, fy: Float, score: Float)] = []
        let g = 6
        for j in 0..<g { for i in 0..<g {
            var best: Float = 0, bx = 0, by = 0
            let cx0 = Int(x0 + cw * Float(i) / Float(g)), cx1 = Int(x0 + cw * Float(i + 1) / Float(g))
            let cy0 = Int(y0 + ch * Float(j) / Float(g)), cy1 = Int(y0 + ch * Float(j + 1) / Float(g))
            for y in max(1, cy0)..<max(max(1, cy0), min(h - 1, cy1)) { for x in max(1, cx0)..<max(max(1, cx0), min(w - 1, cx1)) {
                let k = y * w + x
                let gx = l[k + 1] - l[k - 1], gy = l[k + w] - l[k - w]
                let s = (gx * gx + gy * gy).squareRoot()
                if s > best { best = s; bx = x; by = y }
            } }
            cands.append(((Float(bx) - x0) / cw, (Float(by) - y0) / ch, best))
        } }
        var picked: [(fx: Float, fy: Float, score: Float)] = []
        for c in cands.sorted(by: { $0.score > $1.score }) {
            if c.score < 0.04 { break }
            if picked.allSatisfy({ abs($0.fx - c.fx) + abs($0.fy - c.fy) > 0.3 }) { picked.append(c) }
            if picked.count == n { break }
        }
        return picked.map { (min(max($0.fx, 0.05), 0.95), min(max($0.fy, 0.05), 0.95)) }
    }

    /// The gyroscope while a sweep runs: the camera's net turn from where it was at the hero frame
    /// (per axis, with direction, so tremor going back and forth cancels), the largest seen, degrees.
    final class Steadiness {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        private let motion = CMMotionManager()
        #endif
        private var angle = SIMD3<Double>(0, 0, 0)
        private(set) var degrees: Double = 0
        func start() {
            degrees = 0; angle = .zero
            #if os(iOS) && !targetEnvironment(macCatalyst)
            guard motion.isGyroAvailable else { return }
            motion.gyroUpdateInterval = 1.0 / 100
            var last: TimeInterval?
            motion.startGyroUpdates(to: OperationQueue()) { [weak self] d, _ in
                guard let self, let d else { return }
                if let t = last {
                    let dt = d.timestamp - t
                    self.angle += SIMD3(d.rotationRate.x, d.rotationRate.y, d.rotationRate.z) * dt
                    let net = (self.angle * self.angle).sum().squareRoot() * 57.2958
                    if net > self.degrees { self.degrees = net }
                }
                last = d.timestamp
            }
            #endif
        }
        func stop() {
            #if os(iOS) && !targetEnvironment(macCatalyst)
            motion.stopGyroUpdates()
            #endif
        }
    }
}
