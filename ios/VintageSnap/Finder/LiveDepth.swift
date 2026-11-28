import Foundation
import Metal

extension LiveFrames {
    /// The newest frame (the whole uncropped picture) as an 8-bit picture, from the smallest mip
    /// level at least `minWidth` wide: the live depth's input.
    func picture(minWidth: Int) -> Picture8? {
        guard let t = texture else { return nil }
        var level = 0
        while level < t.mipmapLevelCount - 1 && (t.width >> (level + 1)) >= minWidth { level += 1 }
        let w = max(1, t.width >> level), h = max(1, t.height >> level)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: level) }
        if t.pixelFormat == .bgra8Unorm { for i in stride(from: 0, to: px.count, by: 4) { px.swapAt(i, i + 2) } }
        return Picture8(width: w, height: h, rgba: px)
    }
}

/// A depth map of the finder's picture, live (Android 0.1.8 Body.LiveDepth): Depth Anything at
/// 168 x 224 on a small copy of the frame three or so times a second, put to scale by Metric3D
/// run on the frame every couple of seconds. Android scales it by the lens's calibrated focus
/// distance; iOS has none, so it takes the scale the print takes (Metric3D's fit), and the
/// finder and the print agree on where things are.
final class LiveDepth: @unchecked Sendable {
    /// One map: relative depth (texture, r32Float, over the whole frame) and disparity = a + b x relative.
    struct State {
        let texture: MTLTexture
        let map: DepthMap
        let a: Float, b: Float
        /// The scene's far end (2nd percentile of disparity): where the ring's infinity focuses.
        let farD: Float
        /// The subject at the frame's centre (dioptres), eased over a few maps: the split prism.
        let centreD: Float
        func disparity(atFrameX x: Float, y: Float) -> Float { max(a + b * map.medianAround(x, y, radius: 0.03), 0) }
    }

    private let lock = NSLock()
    private var current: State?
    var state: State? { lock.lock(); defer { lock.unlock() }; return current }

    private let frames: LiveFrames
    private let queue = DispatchQueue(label: "app.vintagesnap.livedepth", qos: .utility)
    private var running = false
    /// The camera's focal length over the frame's long side (Metric3D's camera), set as cameras change.
    var focalOverLong: Float = 26 / 36
    /// Held off while a frame is being developed (the CPU is the print's).
    var paused = false

    init(frames: LiveFrames) { self.frames = frames }

    func start() {
        guard !running else { return }
        running = true
        queue.async { [self] in loop() }
    }
    func stop() { running = false }

    private func loop() {
        guard let rel = try? DepthModel(inH: 168, inW: 224) else { print("[live] no live depth model"); running = false; return }
        var metric: MetricDepthModel?
        var metricMap: DepthMap?, lastMetric = Date.distantPast
        var centre: Float?
        var n = 0
        while running {
            if paused { Thread.sleep(forTimeInterval: 0.3); continue }
            guard let pic = frames.picture(minWidth: 168) else { Thread.sleep(forTimeInterval: 0.3); continue }
            let t0 = Date()
            guard let (map, _) = try? rel.estimate(pic) else { Thread.sleep(forTimeInterval: 0.5); continue }
            // the scale: Metric3D on a larger copy now and then (the camera moves; its map stays roughly right)
            if Date().timeIntervalSince(lastMetric) > 2.5, let big = frames.picture(minWidth: 392) {
                if metric == nil { metric = try? MetricDepthModel() }
                if let m = try? metric?.estimate(big, focalOverLong: focalOverLong) { metricMap = m }
                lastMetric = Date()
            }
            var a: Float = 0.3, b: Float = 2          // without Metric3D: 0.5 m to 3 m, a guess
            if let md = metricMap {
                let f = MetricDepthModel.fit(rel: map, metric: md)
                b = max(f.a, 1e-3); a = f.b
                a = max(a, 1 / 60 - b * (map.data.min() ?? 0))     // nothing beyond 60 m
            }
            let sorted = map.data.sorted()
            let farD = max(a + b * sorted[Int(Double(sorted.count) * 0.02)], 0)
            let c = max(a + b * map.medianAround(0.5, 0.5, radius: 0.03), 0)
            centre = centre.map { $0 + (c - $0) * 0.4 } ?? c
            let tex = GPU.shared.texture(map.width, map.height, .r32Float, usage: .shaderRead)
            map.data.withUnsafeBytes { tex.replace(region: MTLRegionMake2D(0, 0, map.width, map.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: map.width * 4) }
            let s = State(texture: tex, map: map, a: a, b: b, farD: farD, centreD: centre!)
            lock.lock(); current = s; lock.unlock()
            n += 1
            if n == 1 || n % 50 == 0 {
                print(String(format: "[live] map %d (%dx%d) in %.0f ms · scene %.2f to %.2f m · centre %.2f m", n, map.width, map.height,
                             Date().timeIntervalSince(t0) * 1000, 1 / max(a + b, 1e-3), 1 / max(farD, 1e-3), 1 / max(centre!, 1e-3)))
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }
}
