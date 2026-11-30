import Foundation
import Metal
import simd

/// Mirrors `RawSRParams` in RawSR.metal.
private struct RawSRParams {
    var camToXyz: simd_float3x3
    var black: SIMD4<Float>
    var neutral: SIMD4<Float>
    var rect: SIMD4<Float>
    var tileUv: SIMD2<Float>
    var sigma: SIMD2<Float>
    var origin: SIMD2<Int32>
    var white: Float
    var n: Int32
    var cfa: Int32
    var rotate: Int32
    var hasShading: Int32
}

/// The print's picture merged at super-resolution from the RAW burst RawMerge kept
/// (`<name>.burst.json` and its frames; Android 0.1.25 RawSuperRes): RawSR.metal gathers every
/// frame's photosites onto the print's own grid, each frame at its sub-photosite place. For lenses
/// that crop the camera a lot, where one demosaiced frame would leave the print short of pixels.
enum RawSuperRes {
    /// The burst file beside a negative, when there is one with more than one frame.
    static func burstJSON(for raw16: URL) -> URL? {
        let u = raw16.deletingLastPathComponent().appendingPathComponent(raw16.deletingPathExtension().lastPathComponent + ".burst.json")
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// The burst's frames and burst.json, once the print is made (they are only for development).
    static func removeBurst(for raw16: URL) {
        guard let j = burstJSON(for: raw16),
              let b = try? JSONSerialization.jsonObject(with: Data(contentsOf: j)) as? [String: Any] else { return }
        let dir = j.deletingLastPathComponent()
        for f in (b["frames"] as? [[String: Any]]) ?? [] { if let n = f["file"] as? String { try? FileManager.default.removeItem(at: dir.appendingPathComponent(n)) } }
        try? FileManager.default.removeItem(at: j)
    }

    /// `rect`: what to cover, upright uv of the camera's whole frame (origin, size); `outW` x `outH`:
    /// the texture made. An upright, scene-linear RGBA16F texture with mips, or nil.
    static func develop(burstJSON: URL, negative neg: RawNegative, mergedFrames: Int, rect: SIMD4<Float>,
                        outW: Int, outH: Int, crop: Float = 2) -> MTLTexture? {
        guard let b = try? JSONSerialization.jsonObject(with: Data(contentsOf: burstJSON)) as? [String: Any],
              let w = (b["width"] as? NSNumber)?.intValue, let h = (b["height"] as? NSNumber)?.intValue,
              var frames = b["frames"] as? [[String: Any]] else { return nil }
        let n = min(frames.count, 8)
        if n < 2 { return nil }
        let dir = burstJSON.deletingLastPathComponent()
        let t0 = Date()
        let gpu = GPU.shared
        let tile = (b["tile"] as? NSNumber)?.intValue ?? 32
        let tx = (b["tx"] as? NSNumber)?.intValue ?? (w + tile - 1) / tile
        let ty = (b["ty"] as? NSNumber)?.intValue ?? (h + tile - 1) / tile

        // the frames, as layers of one integer texture
        let ad = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Uint, width: w, height: h, mipmapped: false)
        ad.textureType = .type2DArray; ad.arrayLength = n; ad.usage = .shaderRead; ad.storageMode = .shared
        guard let arr = gpu.device.makeTexture(descriptor: ad) else { return nil }
        var raws: [Data] = []
        for k in 0..<n {
            guard let name = frames[k]["file"] as? String,
                  let d = try? Data(contentsOf: dir.appendingPathComponent(name), options: .alwaysMapped), d.count >= w * h * 2 else { return nil }
            d.withUnsafeBytes { p in
                arr.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, slice: k, withBytes: p.baseAddress!,
                            bytesPerRow: w * 2, bytesPerImage: w * h * 2)
            }
            raws.append(d)
        }
        var wts = [Float16](repeating: 1, count: tx * ty * n)
        for k in 0..<n {
            if let a = frames[k]["weights"] as? [NSNumber] { for i in 0..<min(a.count, tx * ty) { wts[k * tx * ty + i] = Float16(a[i].floatValue) } }
        }
        let wd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: tx, height: ty, mipmapped: false)
        wd.textureType = .type2DArray; wd.arrayLength = n; wd.usage = .shaderRead; wd.storageMode = .shared
        guard let wtex = gpu.device.makeTexture(descriptor: wd) else { return nil }
        wts.withUnsafeBytes { p in
            for k in 0..<n {
                wtex.replace(region: MTLRegionMake2D(0, 0, tx, ty), mipmapLevel: 0, slice: k,
                             withBytes: p.baseAddress! + k * tx * ty * 2, bytesPerRow: tx * 2, bytesPerImage: tx * ty * 2)
            }
        }

        // each frame's affine map onto the first (L, t), fitted here (Lucas-Kanade on 2 x 2 binned
        // copies, over the crop) from the shift the merge found
        let ta = Date()
        let blackArr = (b["black"] as? [NSNumber])?.map(\.floatValue) ?? [neg.black.x, neg.black.y, neg.black.z, neg.black.w]
        let blackL = blackArr.prefix(4).reduce(0, +) / 4
        func shorts(_ d: Data) -> [UInt16] { d.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self).prefix(w * h)) }.map { UInt16(littleEndian: $0) } }
        let refBin = binned(shorts(raws[0]), w, h, blackL)
        for k in 1..<n where frames[k]["aff"] == nil {
            let exBin = binned(shorts(raws[k]), w, h, blackL)
            let dx = (frames[k]["dx"] as? NSNumber)?.floatValue ?? 0, dy = (frames[k]["dy"] as? NSNumber)?.floatValue ?? 0
            if let fit = fitAffine(refBin, exBin, w / 2, h / 2, dx / 2, dy / 2, crop) { frames[k]["aff"] = fit.map { Double($0) } }
        }
        print("[super-res] alignment: \(Int(Date().timeIntervalSince(ta) * 1000)) ms")
        var aff = [SIMD4<Float>](repeating: .zero, count: 2 * n)
        for k in 0..<n {
            if let a = (frames[k]["aff"] as? [Double])?.map(Float.init), a.count == 6 {
                aff[2 * k] = SIMD4(a[0], a[1], a[2], a[3]); aff[2 * k + 1] = SIMD4(a[4], a[5], 0, 0)
            } else {
                let dx = (frames[k]["dx"] as? NSNumber)?.floatValue ?? 0, dy = (frames[k]["dy"] as? NSNumber)?.floatValue ?? 0
                aff[2 * k] = SIMD4(1, 0, 0, 1); aff[2 * k + 1] = SIMD4(dx, dy, 0, 0)
            }
        }

        let (shading, hasShading) = RawDeveloper.shadingTexture(neg)
        // the single frames' own levels (the merged negative's may be scaled by its frame count)
        let div: Float = b["white"] == nil && mergedFrames > 1 ? Float(mergedFrames) : 1
        let bl = blackArr.count >= 4 ? SIMD4(blackArr[0], blackArr[1], blackArr[2], blackArr[3]) : neg.black
        let white = (b["white"] as? NSNumber)?.floatValue ?? neg.white / div
        let out = gpu.texture(outW, outH, .rgba16Float, mips: true)
        var P = RawSRParams(camToXyz: neg.forward, black: b["black"] != nil ? bl : bl / div, neutral: SIMD4(neg.neutral, 0), rect: rect,
                            tileUv: SIMD2(1 / Float(tile * tx), 1 / Float(tile * ty)), sigma: SIMD2(0.52, 0.80), origin: .zero,
                            white: white, n: Int32(n), cfa: Int32(neg.cfa), rotate: Int32(neg.orientation), hasShading: hasShading ? 1 : 0)
        // in strips (each a short dispatch: the GPU isn't held long enough to be reset)
        let strip = 192
        var y = 0
        while y < outH {
            P.origin = SIMD2(0, Int32(y))
            let cb = gpu.queue.makeCommandBuffer()!
            let enc = cb.makeComputeCommandEncoder()!
            enc.setTexture(arr, index: 0); enc.setTexture(wtex, index: 1); enc.setTexture(shading, index: 2); enc.setTexture(out, index: 3)
            enc.setBytes(&P, length: MemoryLayout<RawSRParams>.stride, index: 0)
            enc.setBytes(aff, length: MemoryLayout<SIMD4<Float>>.stride * aff.count, index: 1)
            gpu.dispatch(enc, gpu.kernel("rawsr"), outW, min(strip, outH - y))
            enc.endEncoding()
            cb.commit(); cb.waitUntilCompleted()
            y += strip
        }
        let cb = gpu.queue.makeCommandBuffer()!
        let blit = cb.makeBlitCommandEncoder()!
        blit.generateMipmaps(for: out)
        blit.endEncoding()
        cb.commit(); cb.waitUntilCompleted()
        let shifts = (0..<n).map { String(format: "%.2f,%.2f", aff[2 * $0 + 1].x, aff[2 * $0 + 1].y) }.joined(separator: " ")
        print("[super-res] \(n) frames (\(shifts)) -> \(outW)x\(outH) in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        return out
    }

    /// 2 x 2 photosites summed, black taken off: a grey copy at half the size.
    static func binned(_ a: [UInt16], _ w: Int, _ h: Int, _ black: Float) -> [Float] {
        let bw = w / 2, bh = h / 2
        var o = [Float](repeating: 0, count: bw * bh)
        a.withUnsafeBufferPointer { a in
            for y in 0..<bh {
                let r0 = 2 * y * w, r1 = r0 + w
                for x in 0..<bw {
                    let i = 2 * x
                    o[y * bw + x] = Float(Int(a[r0 + i]) + Int(a[r0 + i + 1]) + Int(a[r1 + i]) + Int(a[r1 + i + 1])) - 4 * black
                }
            }
        }
        return o
    }

    /// The frame's precise place against the first, as an affine map (shift, a hand's slight turn,
    /// a rolling shutter's skew), fitted by Gauss-Newton (Lucas-Kanade) over the lens's crop on the
    /// binned images, from the shift (`sx`, `sy`, binned px) the merge found. Returns, in photosites,
    /// [l00, l01, l10, l11, t0, t1]: frame k's photosite for the first's q is L q + t; or nil.
    static func fitAffine(_ a: [Float], _ b: [Float], _ w: Int, _ h: Int, _ sx: Float, _ sy: Float, _ crop: Float) -> [Float]? {
        // a light blur steadies the gradients
        func blur(_ src: [Float]) -> [Float] {
            var t = [Float](repeating: 0, count: w * h), o = t
            for y in 0..<h { for x in 0..<w {
                t[y * w + x] = 0.25 * src[y * w + max(x - 1, 0)] + 0.5 * src[y * w + x] + 0.25 * src[y * w + min(x + 1, w - 1)]
            } }
            for y in 0..<h { for x in 0..<w {
                o[y * w + x] = 0.25 * t[max(y - 1, 0) * w + x] + 0.5 * t[y * w + x] + 0.25 * t[min(y + 1, h - 1) * w + x]
            } }
            return o
        }
        let cw = min(Float(w) / max(crop, 1) * 1.25, Float(w) - 40), ch = min(Float(h) / max(crop, 1) * 1.25, Float(h) - 40)
        let A = blur(a), B = blur(b)
        let cx = Double(w) / 2, cy = Double(h) / 2
        let x0 = Int(cx - Double(cw) / 2), x1 = Int(cx + Double(cw) / 2), y0 = Int(cy - Double(ch) / 2), y1 = Int(cy + Double(ch) / 2)
        let step = max(1, Int((Double((x1 - x0) * (y1 - y0)) / 60_000).squareRoot().rounded()))
        // p: a, b, tx, c, d, ty about the centre: x' = (1+a) xc + b yc + tx + cx
        var p: [Double] = [0, 0, Double(sx), 0, 0, Double(sy)]
        func sample(_ img: [Float], _ x: Double, _ y: Double) -> Float {
            let xi = Int(floor(x)), yi = Int(floor(y))
            if xi < 1 || yi < 1 || xi >= w - 2 || yi >= h - 2 { return .nan }
            let fx = Float(x - Double(xi)), fy = Float(y - Double(yi))
            let i = yi * w + xi
            let top = img[i] + (img[i + 1] - img[i]) * fx, bot = img[i + w] + (img[i + w + 1] - img[i + w]) * fx
            return top + (bot - top) * fy
        }
        var scale = 1.0
        for iter in 0..<20 {
            var H = [Double](repeating: 0, count: 36), g = [Double](repeating: 0, count: 6), n = 0
            var errs: [Float] = []
            var y = y0
            while y < y1 {
                var x = x0
                while x < x1 {
                    let xc = Double(x) - cx, yc = Double(y) - cy
                    let wx = (1 + p[0]) * xc + p[1] * yc + p[2] + cx, wy = p[3] * xc + (1 + p[4]) * yc + p[5] + cy
                    let iv = sample(B, wx, wy)
                    if !iv.isNaN {
                        let gx = Double((sample(B, wx + 1, wy) - sample(B, wx - 1, wy)) * 0.5)
                        let gy = Double((sample(B, wx, wy + 1) - sample(B, wx, wy - 1)) * 0.5)
                        if !gx.isNaN && !gy.isNaN {
                            let e = Double(iv - A[y * w + x])
                            // Huber: big disagreements (motion) pulled in
                            let r = abs(e) / scale
                            let wt = r <= 1.345 ? 1.0 : 1.345 / r
                            let j = [gx * xc, gx * yc, gx, gy * xc, gy * yc, gy]
                            for u in 0..<6 { g[u] += wt * j[u] * e; for v in u..<6 { H[u * 6 + v] += wt * j[u] * j[v] } }
                            n += 1; if errs.count < 4000 && (n & 15) == 0 { errs.append(Float(abs(e))) }
                        }
                    }
                    x += step
                }
                y += step
            }
            if n < 1000 { print("[super-res] fit: too little overlap"); return nil }
            for u in 0..<6 { for v in 0..<u { H[u * 6 + v] = H[v * 6 + u] } }
            // the first few steps move only the shift (a big hand movement first), then all six
            let d: [Double]
            if iter < 4 {
                let a2 = H[2 * 6 + 2], b2 = H[2 * 6 + 5], c2 = H[5 * 6 + 5], det = a2 * c2 - b2 * b2
                if abs(det) < 1e-12 { return nil }
                d = [0, 0, (c2 * g[2] - b2 * g[5]) / det, 0, 0, (a2 * g[5] - b2 * g[2]) / det]
            } else {
                guard let s = solve6(H, g) else { return nil }
                d = s
            }
            for u in 0..<6 { p[u] -= d[u] }
            errs.sort(); if !errs.isEmpty { scale = max(Double(errs[errs.count / 2]) * 1.4826, 1e-3) }
            if iter >= 4 && abs(d[2]) < 0.002 && abs(d[5]) < 0.002 && abs(d[0]) < 1e-6 && abs(d[4]) < 1e-6 { break }
        }
        if abs(p[2] - Double(sx)) > 8 || abs(p[5] - Double(sy)) > 8 || abs(p[0]) > 0.03 || abs(p[1]) > 0.03 || abs(p[3]) > 0.03 || abs(p[4]) > 0.03 {
            print(String(format: "[super-res] fit off its start (%.2f,%.2f vs %.2f,%.2f; %.4f %.4f): not used", p[2], p[5], sx, sy, p[0], p[1]))
            return nil
        }
        // binned centred -> photosites: binned centre xb = (xs - 0.5) / 2; xs' = 2 xb' + 0.5
        let l00 = 1 + p[0], l01 = p[1], l10 = p[3], l11 = 1 + p[4]
        let ox = 0.5 + 2 * cx, oy = 0.5 + 2 * cy
        let t0 = 2 * p[2] + ox - (l00 * ox + l01 * oy), t1 = 2 * p[5] + oy - (l10 * ox + l11 * oy)
        return [l00, l01, l10, l11, t0, t1].map(Float.init)
    }

    private static func solve6(_ Hm: [Double], _ g: [Double]) -> [Double]? {
        var a = (0..<6).map { r in (0..<7).map { c in c < 6 ? Hm[r * 6 + c] : g[r] } }
        for c in 0..<6 {
            var piv = c
            for r in (c + 1)..<6 where abs(a[r][c]) > abs(a[piv][c]) { piv = r }
            if abs(a[piv][c]) < 1e-12 { return nil }
            a.swapAt(c, piv)
            for r in 0..<6 where r != c {
                let f = a[r][c] / a[c][c]
                for k in c..<7 { a[r][k] -= f * a[c][k] }
            }
        }
        return (0..<6).map { a[$0][6] / a[$0][$0] }
    }
}
