import Foundation

/// Where the phone's picture is sharp, by depth (Android engine/Sharpness.kt): the contrast-
/// normalised Laplacian of the picture the depth network saw, grouped by its disparity. What
/// is sharpest is what the lens was focused on.
enum Sharpness {
    /// The disparity (0...1) whose pixels are sharpest, and how much sharper they are than the
    /// median depth's; nil when no depth clearly stands out.
    static func peak(_ picture: Picture8, _ depth: DepthMap, bins: Int = 24) -> (Float, Float)? {
        let w = depth.width, h = depth.height
        let bmp = picture.width == w && picture.height == h ? picture : picture.scaled(w, h)
        var l = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let r = Float(bmp.rgba[4 * i]), g = Float(bmp.rgba[4 * i + 1]), b = Float(bmp.rgba[4 * i + 2])
            l[i] = ((0.2126 * r + 0.7152 * g + 0.0722 * b) / 255).squareRoot()
        }
        var sum = [Double](repeating: 0, count: bins), n = [Int](repeating: 0, count: bins)
        for y in 2..<(h - 2) {
            for x in 2..<(w - 2) {
                let i = y * w + x
                let lap = abs(4 * l[i] - l[i - 1] - l[i + 1] - l[i - w] - l[i + w])
                let mean = (l[i - 2] + l[i + 2] + l[i - 2 * w] + l[i + 2 * w]) / 4
                let s = lap / (mean + 0.05)
                let b = min(max(Int(depth.data[i] * Float(bins)), 0), bins - 1)
                sum[b] += Double(s); n[b] += 1
            }
        }
        let total = max(n.reduce(0, +), 1)
        let means = (0..<bins).map { Double(n[$0]) >= Double(total) * 0.01 ? sum[$0] / Double(n[$0]) : -1 }
        let valid = means.filter { $0 > 0 }.sorted()
        if valid.count < 3 { return nil }
        let best = means.indices.max { means[$0] < means[$1] }!
        let median = valid[valid.count / 2]
        let prominence = Float(means[best] / median)
        return prominence >= 1.6 ? ((Float(best) + 0.5) / Float(bins), prominence) : nil
    }
}
