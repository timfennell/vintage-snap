import Foundation
import Metal
import simd

/// A parallax capture's own measured depth (Android ArDepth.kt): the frames' LiDAR depth where the
/// phone has it, and stereo from the three frames themselves (StereoDepth), brought onto the hero's
/// print and used to make Depth Anything's relative depth metric:
///  - where the samples land: by angle (ARKit's intrinsics into the hero camera's), at the quarter
///    turn and small offset where the centre frame best matches the hero picture (normalised
///    cross-correlation; no clear match, no parallax depth);
///  - a robust line, disparity = a + b x relative, through all of them;
///  - then what's left over, region by region: a smooth correction added to the relative depth, so
///    the network keeps its fine edges and the measurements decide which parts are near and far.
/// Also the background plate: what lies behind the foreground, from the side frames.
final class ArDepth {
    private let fx: [Float], fy: [Float], disp: [Float], wt: [Float]
    let match: Float
    private let geo: Geo
    var size: Int { fx.count }

    /// How the parallax frames sit against the print (for the plate).
    private struct Geo {
        let dir: URL, frames: [String: [String: Any]], rot: Int, dx: Float, dy: Float
        let fullW: Int, fullH: Int, crop: (x: Float, y: Float, w: Float, h: Float), heroF: Float
    }

    private init(_ fx: [Float], _ fy: [Float], _ disp: [Float], _ wt: [Float], _ match: Float, _ geo: Geo) {
        self.fx = fx; self.fy = fy; self.disp = disp; self.wt = wt; self.match = match; self.geo = geo
    }

    /// The measurement near (fx, fy) on the print: the median disparity (1/m) within `r`, or nil
    /// with fewer than six there.
    func disparityAround(_ x: Float, _ y: Float, r: Float = 0.05) -> Float? {
        var v: [Float] = []
        for i in 0..<size {
            let dx = fx[i] - x, dy = (fy[i] - y) * 1.5
            if dx * dx + dy * dy < r * r { v.append(disp[i]) }
        }
        guard v.count >= 6 else { return nil }
        v.sort(); return v[v.count / 2]
    }

    /// The relative depth corrected region by region (still relative: a + b x data is the metric
    /// disparity) and (b, a); nil with too little to go on.
    func calibrate(_ dm: DepthMap) -> (DepthMap, b: Float, a: Float)? {
        guard size >= 40 else { return nil }
        let rel = (0..<size).map { Self.sample(dm, fx[$0], fy[$0]) }
        guard let (b, a) = Self.fitLine(rel, disp, wt), b > 1e-4 else { print("[parallax] no usable slope"); return nil }
        let dense = size > 4000
        let gw = dense ? 24 : 12, gh = dense ? 36 : 18
        var acc = [Float](repeating: 0, count: gw * gh), wsum = acc
        let sigma: Float = dense ? 1.4 : 1.1
        for i in 0..<size {
            let pred = a + b * rel[i]
            let lim = 0.6 * max(abs(pred), 0.02)
            let r = min(max(disp[i] - pred, -lim), lim)
            let gx = fx[i] * Float(gw) - 0.5, gy = fy[i] * Float(gh) - 0.5
            for cy in max(0, Int(gy - 4))...min(gh - 1, max(0, Int(gy + 4))) {
                for cx in max(0, Int(gx - 4))...min(gw - 1, max(0, Int(gx + 4))) {
                    let d2 = (Float(cx) - gx) * (Float(cx) - gx) + (Float(cy) - gy) * (Float(cy) - gy)
                    let k = wt[i] * exp(-d2 / (2 * sigma * sigma))
                    acc[cy * gw + cx] += k * r; wsum[cy * gw + cx] += k
                }
            }
        }
        let grid = (0..<(gw * gh)).map { acc[$0] / (wsum[$0] + 0.6) }
        var out = dm.data, moved: Float = 0
        for y in 0..<dm.height { for x in 0..<dm.width {
            let gx = min(max((Float(x) + 0.5) / Float(dm.width) * Float(gw) - 0.5, 0), Float(gw - 1))
            let gy = min(max((Float(y) + 0.5) / Float(dm.height) * Float(gh) - 0.5, 0), Float(gh - 1))
            let x0 = min(Int(gx), gw - 2), y0 = min(Int(gy), gh - 2)
            let tx = gx - Float(x0), ty = gy - Float(y0)
            let g = (grid[y0 * gw + x0] * (1 - tx) + grid[y0 * gw + x0 + 1] * tx) * (1 - ty)
                  + (grid[(y0 + 1) * gw + x0] * (1 - tx) + grid[(y0 + 1) * gw + x0 + 1] * tx) * ty
            out[y * dm.width + x] += g / b
            moved = max(moved, abs(g))
        } }
        print(String(format: "[parallax] %d samples (match %.2f): disparity = %.3f x rel + %.3f (rel 1 at %.2f m, rel 0 at %.2f m), local correction up to %.3f /m",
                     size, match, b, a, 1 / max(a + b, 1e-3), 1 / max(a, 1e-3), moved))
        return (DepthMap(width: dm.width, height: dm.height, data: out), b, a)
    }

    // MARK: loading

    private static func mat(_ j: [String: Any]) -> simd_float4x4? {
        guard let a = j["pose"] as? [NSNumber], a.count == 16 else { return nil }
        let f = a.map(\.floatValue)
        return simd_float4x4(columns: (SIMD4(f[0], f[1], f[2], f[3]), SIMD4(f[4], f[5], f[6], f[7]), SIMD4(f[8], f[9], f[10], f[11]), SIMD4(f[12], f[13], f[14], f[15])))
    }
    private static func pair(_ j: [String: Any], _ k: String) -> (Float, Float)? {
        guard let a = j[k] as? [NSNumber], a.count >= 2 else { return nil }
        return (a[0].floatValue, a[1].floatValue)
    }

    /// Loads the parallax capture beside the negative (`<name>.par/`). `photo` is the upright hero
    /// picture as printed (the lens's crop of the `fullW` x `fullH` upright frame at `crop`, in
    /// full-frame pixels); `focalOverLong` the hero camera's focal length over its long side.
    static func load(beside raw16: URL, photo: Picture8, fullW: Int, fullH: Int, crop: (x: Float, y: Float, w: Float, h: Float), focalOverLong: Float) -> ArDepth? {
        let dir = raw16.deletingPathExtension().appendingPathExtension("par")
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("parallax.json")),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let frames = root["frames"] as? [String: [String: Any]], let c = frames["centre"],
              let iw = (c["width"] as? NSNumber)?.floatValue, let ih = (c["height"] as? NSNumber)?.floatValue,
              let (afx, afy) = pair(c, "focal"), let (acx, acy) = pair(c, "principal"), let cm = mat(c) else { return nil }
        let centreInv = cm.inverse
        let heroF = focalOverLong * Float(max(fullW, fullH))
        guard let centre = Picture8.load(dir.appendingPathComponent("centre.jpg"), upright: false),
              let best = register(centre, iw, ih, afx, afy, acx, acy, photo, fullW, fullH, crop, heroF), best.score >= 0.35 else {
            print("[parallax] its view doesn't match the hero's: not used"); return nil
        }
        var fxs: [Float] = [], fys: [Float] = [], ds: [Float] = [], ws: [Float] = []
        var total = 0
        // the frames' LiDAR depth, carried into the centre camera by the poses, then onto the print
        for (name, fj) in frames {
            guard let dj = fj["depth16"] as? [String: Any], let dw = dj["width"] as? Int, let dh = dj["height"] as? Int,
                  let stride = dj["rowStride"] as? Int, let bytes = try? Data(contentsOf: dir.appendingPathComponent("\(name).depth16")),
                  let (ffx, ffy) = pair(fj, "focal"), let (fcx, fcy) = pair(fj, "principal"), let m = mat(fj),
                  let fw = (fj["width"] as? NSNumber)?.floatValue, let fh = (fj["height"] as? NSNumber)?.floatValue else { continue }
            let conf = try? Data(contentsOf: dir.appendingPathComponent("\(name).conf8"))
            let confStride = ((fj["conf8"] as? [String: Any])?["rowStride"] as? Int) ?? dw
            let su = fw / Float(dw), sv = fh / Float(dh)
            var used = 0
            bytes.withUnsafeBytes { raw in
                for j in 0..<dh { for i in 0..<dw {
                    let off = j * stride + i * 2
                    guard off + 1 < raw.count else { continue }
                    let mm = Int(raw[off]) | (Int(raw[off + 1]) << 8)
                    if mm < 150 || mm > 15000 { continue }
                    total += 1
                    let cf: Float = conf.map { Float($0[j * confStride + i]) / 255 } ?? 1
                    if cf < 0.25 { continue }
                    let d = Float(mm) / 1000
                    let pin = SIMD4(((Float(i) + 0.5) * su - fcx) / ffx * d, -((Float(j) + 0.5) * sv - fcy) / ffy * d, -d, 1)
                    let pc = centreInv * (m * pin)
                    let z = -pc.z
                    if z < 0.1 { continue }
                    guard let p = toPrint(pc.x / z, -pc.y / z, best, fullW, fullH, crop, heroF) else { continue }
                    fxs.append(p.0); fys.append(p.1); ds.append(1 / z); ws.append(cf / (1 + (z / 3) * (z / 3)))
                    used += 1
                } }
            }
            print("[parallax] LiDAR depth: \(name) gives \(used) points on the print")
        }
        // stereo from the three frames themselves, over the distances seen (with room either side)
        let sorted = ds.sorted()
        let nearM = sorted.count > 20 ? min(max(1 / sorted[Int(Double(sorted.count) * 0.98)] * 0.6, 0.2), 5) : 0.3
        let farM = sorted.count > 20 ? min(max(1 / sorted[Int(Double(sorted.count) * 0.02)] * 2.5, nearM * 3), 60) : 30
        if let st = StereoDepth.compute(dir: dir, frames: frames, nearM: nearM, farM: farM) {
            var on = 0
            for i in st.u.indices {
                guard let p = toPrint((st.u[i] - acx) / afx, (st.v[i] - acy) / afy, best, fullW, fullH, crop, heroF) else { continue }
                fxs.append(p.0); fys.append(p.1); ds.append(st.disp[i]); ws.append(st.weight[i]); on += 1
            }
            print("[parallax] stereo: \(on) points on the print")
        }
        print(String(format: "[parallax] turn %d deg, offset %.3f, %.3f, match %.2f, %d of %d samples on the print", best.rot, best.dx, best.dy, best.score, fxs.count, total))
        return ArDepth(fxs, fys, ds, ws, best.score, Geo(dir: dir, frames: frames, rot: best.rot, dx: best.dx, dy: best.dy,
                                                        fullW: fullW, fullH: fullH, crop: crop, heroF: heroF))
    }

    private struct Reg { let rot: Int; let dx: Float; let dy: Float; let score: Float }

    private static func turn(_ x: Float, _ y: Float, _ rot: Int) -> (Float, Float) {
        switch rot { case 90: return (-y, x); case 180: return (-x, -y); case 270: return (y, -x); default: return (x, y) }
    }
    private static func unturn(_ x: Float, _ y: Float, _ rot: Int) -> (Float, Float) {
        switch rot { case 90: return (y, -x); case 180: return (-x, -y); case 270: return (-y, x); default: return (x, y) }
    }

    /// A sensor-normalised direction to fractions of the print, or nil off it.
    private static func toPrint(_ x: Float, _ y: Float, _ r: Reg, _ fullW: Int, _ fullH: Int, _ crop: (x: Float, y: Float, w: Float, h: Float), _ heroF: Float) -> (Float, Float)? {
        let (ux, uy) = turn(x, y, r.rot)
        let px = Float(fullW) / 2 + (ux + r.dx) * heroF, py = Float(fullH) / 2 + (uy + r.dy) * heroF
        let fx = (px - crop.x) / crop.w, fy = (py - crop.y) / crop.h
        return fx >= 0 && fx <= 1 && fy >= 0 && fy <= 1 ? (fx, fy) : nil
    }

    /// The quarter turn and offset that best lays the centre frame on the print.
    private static func register(_ centre: Picture8, _ iw: Float, _ ih: Float, _ afx: Float, _ afy: Float, _ acx: Float, _ acy: Float,
                                 _ photo: Picture8, _ fullW: Int, _ fullH: Int, _ crop: (x: Float, y: Float, w: Float, h: Float), _ heroF: Float) -> Reg? {
        let cs = centre.scaled(240, max(1, 240 * centre.height / centre.width))
        let ps = photo.scaled(96, max(1, 96 * photo.height / photo.width))
        func grey(_ b: Picture8, _ x: Float, _ y: Float) -> Float? {
            let xi = Int(x), yi = Int(y)
            guard x >= 0, y >= 0, xi < b.width, yi < b.height else { return nil }
            let i = (yi * b.width + xi) * 4
            return 0.299 * Float(b.rgba[i]) + 0.587 * Float(b.rgba[i + 1]) + 0.114 * Float(b.rgba[i + 2])
        }
        let n = 24, m = 36
        let heroG = (0..<(n * m)).map { k in grey(ps, (Float(k % n) + 0.5) / Float(n) * Float(ps.width), (Float(k / n) + 0.5) / Float(m) * Float(ps.height))! }
        func score(_ rot: Int, _ dx: Float, _ dy: Float) -> Float {
            var a: [Float] = [], b: [Float] = []
            for k in 0..<(n * m) {
                let fx = (Float(k % n) + 0.5) / Float(n), fy = (Float(k / n) + 0.5) / Float(m)
                let ux = (crop.x + fx * crop.w - Float(fullW) / 2) / heroF - dx
                let uy = (crop.y + fy * crop.h - Float(fullH) / 2) / heroF - dy
                let (sx, sy) = unturn(ux, uy, rot)
                let u = acx + sx * afx, v = acy + sy * afy
                guard let g = grey(cs, u / iw * Float(cs.width), v / ih * Float(cs.height)) else { continue }
                a.append(g); b.append(heroG[k])
            }
            if a.count < n * m / 3 { return -1 }
            let ma = a.reduce(0, +) / Float(a.count), mb = b.reduce(0, +) / Float(b.count)
            var sab: Float = 0, saa: Float = 0, sbb: Float = 0
            for i in a.indices { let p = a[i] - ma, q = b[i] - mb; sab += p * q; saa += p * p; sbb += q * q }
            return sab / max(saa * sbb, 1e-6).squareRoot()
        }
        var best: Reg?
        for rot in [0, 90, 180, 270] { let s = score(rot, 0, 0); if best == nil || s > best!.score { best = Reg(rot: rot, dx: 0, dy: 0, score: s) } }
        guard let r = best else { return nil }
        var b2 = r
        for iy in -6...6 { for ix in -6...6 {
            let s = score(r.rot, Float(ix) * 0.01, Float(iy) * 0.01)
            if s > b2.score { b2 = Reg(rot: r.rot, dx: Float(ix) * 0.01, dy: Float(iy) * 0.01, score: s) }
        } }
        return b2
    }

    private static func sample(_ dm: DepthMap, _ x: Float, _ y: Float) -> Float {
        dm.data[min(max(Int(y * Float(dm.height)), 0), dm.height - 1) * dm.width + min(max(Int(x * Float(dm.width)), 0), dm.width - 1)]
    }

    /// A weighted line y = b x + a, refitted three times without the outliers; (b, a).
    static func fitLine(_ xs: [Float], _ ys: [Float], _ ws: [Float]) -> (Float, Float)? {
        var keep = [Bool](repeating: true, count: xs.count)
        var a: Float = 0, b: Float = 0
        for _ in 0..<3 {
            var sw = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0
            for i in xs.indices where keep[i] {
                let w = Double(ws[i]), x = Double(xs[i]), y = Double(ys[i])
                sw += w; sx += w * x; sy += w * y; sxx += w * x * x; sxy += w * x * y
            }
            let den = sw * sxx - sx * sx
            if abs(den) < 1e-12 { return nil }
            b = Float((sw * sxy - sx * sy) / den); a = Float((sy - Double(b) * sx) / sw)
            let res = xs.indices.map { abs(ys[$0] - (b * xs[$0] + a)) / max(ys[$0], 0.02) }
            let med = res.sorted()[res.count / 2]
            keep = res.map { $0 <= 3 * max(med, 0.03) }
        }
        return (b, a)
    }

    // MARK: the background plate

    /// What lies behind the foreground, from the side frames (the disocclusion fill): for each point
    /// of the depth map's grid, the background's distance there (the farthest depth near it), that
    /// point found in the left and right frames, and of the two the one nearer the local
    /// background's colour, colour-matched to the hero. RGBA floats at dm's size (linear; alpha: how
    /// far behind the background is, 0 where nothing is in front), or nil.
    func plate(_ dm: DepthMap, dispA: Float, dispB: Float, photo: Picture8) -> [Float]? {
        let g = geo
        guard let c = g.frames["centre"], let pc = Self.mat(c) else { return nil }
        struct Side { let T: simd_float4x4; let k: SIMD4<Float>; let w: Int; let h: Int; let px: [Float] }
        func lin(_ v: UInt8) -> Float { let c = Float(v) / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let sv: [Side] = ["left", "right"].compactMap { n in
            guard let j = g.frames[n], let pj = Self.mat(j), let full = Picture8.load(g.dir.appendingPathComponent("\(n).jpg"), upright: false),
                  let (fx, fy) = Self.pair(j, "focal"), let (cx, cy) = Self.pair(j, "principal"), let jw = (j["width"] as? NSNumber)?.floatValue else { return nil }
            let b = full.scaled(full.width / 2, full.height / 2)
            let s = jw / Float(b.width)
            var px = [Float](repeating: 0, count: b.width * b.height * 3)
            for i in 0..<(b.width * b.height) { px[i * 3] = lin(b.rgba[i * 4]); px[i * 3 + 1] = lin(b.rgba[i * 4 + 1]); px[i * 3 + 2] = lin(b.rgba[i * 4 + 2]) }
            return Side(T: pj.inverse * pc, k: SIMD4(fx / s, fy / s, cx / s, cy / s), w: b.width, h: b.height, px: px)
        }
        guard !sv.isEmpty else { return nil }
        let w = dm.width, h = dm.height
        let disp = dm.data.map { max(dispA + dispB * $0, 1e-3) }
        let rad = max(2, w / 20)
        var tmp = [Float](repeating: 0, count: w * h), far = tmp
        for y in 0..<h { for x in 0..<w { var m = Float.greatestFiniteMagnitude; for k in max(0, x - rad)...min(w - 1, x + rad) { m = min(m, disp[y * w + k]) }; tmp[y * w + x] = m } }
        for y in 0..<h { for x in 0..<w { var m = Float.greatestFiniteMagnitude; for k in max(0, y - rad)...min(h - 1, y + rad) { m = min(m, tmp[k * w + x]) }; far[y * w + x] = m } }
        let ps = photo.scaled(w, h)
        var hero = [Float](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) { hero[i * 3] = lin(ps.rgba[i * 4]); hero[i * 3 + 1] = lin(ps.rgba[i * 4 + 1]); hero[i * 3 + 2] = lin(ps.rgba[i * 4 + 2]) }
        func look(_ s: Side, _ fx: Float, _ fy: Float, _ z: Float) -> SIMD3<Float>? {
            let ux = (g.crop.x + fx * g.crop.w - Float(g.fullW) / 2) / g.heroF - g.dx
            let uy = (g.crop.y + fy * g.crop.h - Float(g.fullH) / 2) / g.heroF - g.dy
            let (sx, sy) = Self.unturn(ux, uy, g.rot)
            let po = s.T * SIMD4(sx * z, -sy * z, -z, 1)
            let d = -po.z
            guard d >= 0.05 else { return nil }
            let u = s.k.z + s.k.x * po.x / d, v = s.k.w - s.k.y * po.y / d
            let xi = Int(u), yi = Int(v)
            guard u >= 0, v >= 0, xi < s.w, yi < s.h else { return nil }
            let o = (yi * s.w + xi) * 3
            return SIMD3(s.px[o], s.px[o + 1], s.px[o + 2])
        }
        // each side's colour gain against the hero where nothing is in front
        let gains: [SIMD3<Float>] = sv.map { s in
            var sh = SIMD3<Double>(0, 0, 0), ss = sh
            for y in stride(from: 0, to: h, by: 4) { for x in stride(from: 0, to: w, by: 4) {
                let i = y * w + x
                if disp[i] > far[i] * 1.05 { continue }
                guard let v = look(s, (Float(x) + 0.5) / Float(w), (Float(y) + 0.5) / Float(h), 1 / disp[i]) else { continue }
                sh += SIMD3(Double(hero[i * 3]), Double(hero[i * 3 + 1]), Double(hero[i * 3 + 2])); ss += SIMD3(Double(v.x), Double(v.y), Double(v.z))
            } }
            return SIMD3((0..<3).map { ss[$0] > 1e-6 ? min(max(Float(sh[$0] / ss[$0]), 0.2), 5) : 1 })
        }
        var out = [Float](repeating: 0, count: w * h * 4)
        var filled = 0
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x
            let heroC = SIMD3(hero[i * 3], hero[i * 3 + 1], hero[i * 3 + 2])
            func put(_ c: SIMD3<Float>, _ a: Float) { out[i * 4] = c.x; out[i * 4 + 1] = c.y; out[i * 4 + 2] = c.z; out[i * 4 + 3] = a }
            let behind = 1 - far[i] / disp[i]
            if behind < 0.12 { put(heroC, 0); continue }
            var bg = SIMD3<Float>(0, 0, 0), bn: Float = 0
            let st = max(1, rad / 3)
            for dy in stride(from: -rad, through: rad, by: st) { for dx in stride(from: -rad, through: rad, by: st) {
                let xx = x + dx, yy = y + dy
                guard xx >= 0, yy >= 0, xx < w, yy < h else { continue }
                let j = yy * w + xx
                if disp[j] > far[i] * 1.08 { continue }
                bg += SIMD3(hero[j * 3], hero[j * 3 + 1], hero[j * 3 + 2]); bn += 1
            } }
            if bn == 0 { put(heroC, 0); continue }
            let lb = bg / bn
            var bestErr = Float.greatestFiniteMagnitude, got: SIMD3<Float>?
            for (si, s) in sv.enumerated() {
                guard let v0 = look(s, (Float(x) + 0.5) / Float(w), (Float(y) + 0.5) / Float(h), 1 / far[i]) else { continue }
                let a = v0 * gains[si]
                let dB = abs(a - lb).sum(), dF = abs(a - heroC).sum()
                if dF < dB * 1.5 + 0.03 { continue }                 // still looks like the foreground: keep the blur's own guess
                if dB < bestErr { bestErr = dB; got = a }
            }
            guard let b = got else { put(lb, 0); continue }
            let t = min(max((behind - 0.12) / 0.18, 0), 1)
            put(b, 0.75 * t * t * (3 - 2 * t)); filled += 1
        } }
        // smooth it (seen behind blur; the side frames are a little off): two box passes
        var sm = out
        for pass in 0..<2 {
            let src = pass == 0 ? out : sm
            var dst = src
            for y in 0..<h { for x in 0..<w {
                var acc = SIMD4<Float>(0, 0, 0, 0)
                for k in -3...3 {
                    let xx = pass == 0 ? min(max(x + k, 0), w - 1) : x, yy = pass == 0 ? y : min(max(y + k, 0), h - 1)
                    let j = (yy * w + xx) * 4
                    acc += SIMD4(src[j], src[j + 1], src[j + 2], src[j + 3])
                }
                acc /= 7
                let o = (y * w + x) * 4
                dst[o] = acc.x; dst[o + 1] = acc.y; dst[o + 2] = acc.z; dst[o + 3] = acc.w
            } }
            if pass == 0 { sm = dst } else { out = dst }
        }
        print("[parallax] background plate: \(w)x\(h), \(filled) points filled from the side frames")
        return out
    }
}

/// Stereo depth from a parallax capture's three frames (Android StereoDepth: Stereo.metal's plane
/// sweep with ARKit's poses, no rectification), at a third of the frames' size. The confident points
/// as (u, v) in the centre frame's own pixels with their disparity (1/m) and a weight.
enum StereoDepth {
    struct Points { var u: [Float] = [], v: [Float] = [], disp: [Float] = [], weight: [Float] = [] }
    private struct Params { var tl: simd_float4x4; var tr: simd_float4x4; var k: SIMD4<Float>; var inv: SIMD2<Float>; var planes: Int32; var pad: Int32 = 0 }

    static func compute(dir: URL, frames: [String: [String: Any]], nearM: Float, farM: Float) -> Points? {
        guard let c = frames["centre"], let l = frames["left"], let r = frames["right"],
              let fw = c["width"] as? Int, let fh = c["height"] as? Int,
              let foc = c["focal"] as? [NSNumber], let pp = c["principal"] as? [NSNumber] else { return nil }
        let scale = 3, w = fw / scale, h = fh / scale
        let gpu = GPU.shared
        func grey(_ name: String) -> MTLTexture? {
            guard let p = Picture8.load(dir.appendingPathComponent("\(name).jpg"), upright: false)?.scaled(w, h) else { return nil }
            var f = [Float](repeating: 0, count: w * h)
            for i in 0..<(w * h) { f[i] = (0.299 * Float(p.rgba[i * 4]) + 0.587 * Float(p.rgba[i * 4 + 1]) + 0.114 * Float(p.rgba[i * 4 + 2])) / 255 }
            let t = gpu.texture(w, h, .r32Float, usage: .shaderRead)
            f.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 4) }
            return t
        }
        func pose(_ j: [String: Any]) -> simd_float4x4? {
            guard let a = j["pose"] as? [NSNumber], a.count == 16 else { return nil }
            let f = a.map(\.floatValue)
            return simd_float4x4(columns: (SIMD4(f[0], f[1], f[2], f[3]), SIMD4(f[4], f[5], f[6], f[7]), SIMD4(f[8], f[9], f[10], f[11]), SIMD4(f[12], f[13], f[14], f[15])))
        }
        guard let tc = grey("centre"), let tl = grey("left"), let tr = grey("right"), let pc = pose(c), let pl = pose(l), let pr = pose(r) else { return nil }
        let out = gpu.texture(w, h, .rgba32Float)
        var p = Params(tl: pl.inverse * pc, tr: pr.inverse * pc,
                       k: SIMD4(foc[0].floatValue / Float(scale), foc[1].floatValue / Float(scale), pp[0].floatValue / Float(scale), pp[1].floatValue / Float(scale)),
                       inv: SIMD2(1 / nearM, 1 / farM), planes: 96)
        let t0 = Date()
        let cb = gpu.queue.makeCommandBuffer()!
        let enc = cb.makeComputeCommandEncoder()!
        enc.setTexture(tc, index: 0); enc.setTexture(tl, index: 1); enc.setTexture(tr, index: 2); enc.setTexture(out, index: 3)
        enc.setBytes(&p, length: MemoryLayout<Params>.stride, index: 0)
        gpu.dispatch(enc, gpu.kernel("stereo_sweep"), w, h)
        enc.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        var res = [Float](repeating: 0, count: w * h * 4)
        res.withUnsafeMutableBytes { out.getBytes($0.baseAddress!, bytesPerRow: w * 16, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0) }
        var pts = Points()
        for yy in stride(from: 0, to: h, by: 2) { for xx in stride(from: 0, to: w, by: 2) {
            let i = (yy * w + xx) * 4
            let inv = res[i], cost = res[i + 1], uniq = res[i + 2], con = res[i + 3]
            if inv <= 0 || cost > 0.25 || uniq > 0.8 || con < 0.02 { continue }
            pts.u.append((Float(xx) + 0.5) * Float(scale)); pts.v.append((Float(yy) + 0.5) * Float(scale)); pts.disp.append(inv)
            pts.weight.append((1 - cost / 0.25) * (1 - uniq) * 0.5)
        } }
        print(String(format: "[parallax] stereo: %dx%d, 96 planes %.2f-%.1f m, %.0f ms; %d confident points", w, h, nearM, farM, Date().timeIntervalSince(t0) * 1000, pts.u.count))
        return pts
    }
}
