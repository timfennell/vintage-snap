import Foundation

/// A burst of RAW frames merged into one negative, in the Bayer domain, before demosaicing
/// (Android 0.1.7 camera/RawMerge.kt, ported line for line): the noise averages down (four
/// frames: about half the noise, a stop cleaner shadows) while the picture stays the first
/// frame's.
///  - Each extra frame is aligned to the first by a whole shift found on a small grey copy (2x2
///    photosites binned, then a quarter of that), coarse then fine; the shift is kept even so the
///    colour pattern stays in register.
///  - In tiles of 32 photosites, a soft weight for how well an extra frame agrees with the first
///    (more than its noise could explain: something moved); a frame that disagrees over more than
///    15% of the tiles is left out entirely; elsewhere the doubt spreads to the neighbouring tiles
///    and the weights blend smoothly between tile centres, so nothing ghosts and no blocks show
///    (Android 0.1.18).
///  - The sum is written back; when white x frames still fits 16 bits it is kept as it is, with
///    the black and white levels scaled to match, else the mean.
enum RawMerge {
    /// Merges running in the background (Android 0.1.25: the shutter isn't held for them), by negative.
    nonisolated(unsafe) private static var running: [String: DispatchGroup] = [:]
    private static let lock = NSLock()

    /// How many frames went into a negative (its .rawmeta.json's mergedFrames).
    static func mergedFrames(_ raw16: URL) -> Int {
        let m = raw16.deletingPathExtension().appendingPathExtension("rawmeta.json")
        guard let d = try? Data(contentsOf: m), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return 1 }
        return (j["mergedFrames"] as? NSNumber)?.intValue ?? 1
    }


    /// Runs `work` (the merge into `raw16`) off the shutter's path.
    static func background(raw16: URL, _ work: @escaping () -> Void) {
        let g = DispatchGroup()
        lock.lock(); running[raw16.path] = g; lock.unlock()
        g.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            work()
            lock.lock(); if running[raw16.path] === g { running[raw16.path] = nil }; lock.unlock()
            g.leave()
        }
    }

    /// Waits for a negative's background merge, if one is running (the developer, before reading it).
    static func wait(for raw16: URL) {
        lock.lock(); let g = running[raw16.path]; lock.unlock()
        if let g { print("[raw merge] the developer waits for the burst merge"); g.wait() }
    }

    /// Merges `extras` (w x h photosites each) into the negative at `raw16` (+ its .rawmeta.json);
    /// returns how many frames went in and each extra's shift (photosites).
    @discardableResult
    /// `saveBurst` (Android 0.1.25, the super-resolution merge): each kept frame is also saved beside
    /// the negative (`<name>.f<k>.raw16`), with where it sits to a fraction of a photosite and its
    /// tile weights, in `<name>.burst.json`, for RawSuperRes at development.
    static func merge(raw16: URL, extras: [[UInt16]], w: Int, h: Int, saveBurst: Bool = false) throws -> (frames: Int, shifts: [(Int, Int)], kept: [Double]) {
        if extras.isEmpty { return (1, [], []) }
        let t0 = Date()
        let metaURL = raw16.deletingPathExtension().appendingPathExtension("rawmeta.json")
        guard var meta = try JSONSerialization.jsonObject(with: Data(contentsOf: metaURL)) as? [String: Any] else { throw NSError(domain: "RawMerge", code: 1) }
        let data = try Data(contentsOf: raw16)
        let ref: [UInt16] = data.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self).prefix(w * h)) }.map { UInt16(littleEndian: $0) }
        let blackArr = (meta["black"] as? [NSNumber])?.map(\.doubleValue) ?? [64, 64, 64, 64]
        let black = Float(blackArr.prefix(4).reduce(0, +) / 4)
        let white = (meta["white"] as? NSNumber)?.floatValue ?? 1023
        let range = max(white - black, 1)

        let bw = w / 2, bh = h / 2
        func binned(_ a: [UInt16]) -> [Float] {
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
        let cw = bw / 4, ch = bh / 4
        func coarse(_ b: [Float]) -> [Float] {
            var o = [Float](repeating: 0, count: cw * ch)
            for y in 0..<ch { for x in 0..<cw {
                var s: Float = 0
                for dy in 0..<4 { for dx in 0..<4 { s += b[(4 * y + dy) * bw + 4 * x + dx] } }
                o[y * cw + x] = s
            } }
            return o
        }
        func sad(_ a: [Float], _ b: [Float], _ aw: Int, _ ah: Int, _ sx: Int, _ sy: Int, _ step: Int, _ margin: Int) -> Float {
            var s: Float = 0, n = 0
            var y = margin
            while y < ah - margin {
                var x = margin
                while x < aw - margin { s += abs(a[y * aw + x] - b[(y + sy) * aw + (x + sx)]); n += 1; x += step }
                y += step
            }
            return s / Float(max(n, 1))
        }
        func ssd(_ a: [Float], _ b: [Float], _ aw: Int, _ ah: Int, _ sx: Int, _ sy: Int, _ step: Int, _ margin: Int) -> Float {
            var s: Float = 0, n = 0
            var y = margin
            while y < ah - margin {
                var x = margin
                while x < aw - margin { let d = a[y * aw + x] - b[(y + sy) * aw + (x + sx)]; s += d * d; n += 1; x += step }
                y += step
            }
            return s / Float(max(n, 1))
        }
        // the shift to a fraction: a parabola through the match's error either side
        func para(_ m: Float, _ z: Float, _ p: Float) -> Float { let d = m - 2 * z + p; return d > 1e-6 ? min(max((m - p) / (2 * d), -0.5), 0.5) : 0 }
        func writeRaw(_ a: [UInt16], _ u: URL) throws { try a.map { $0.littleEndian }.withUnsafeBytes { try Data($0).write(to: u) } }
        let base = raw16.deletingPathExtension().lastPathComponent, dir = raw16.deletingLastPathComponent()
        var burstFrames: [[String: Any]] = []
        if saveBurst {
            let f = base + ".f0.raw16"
            try writeRaw(ref, dir.appendingPathComponent(f))
            burstFrames.append(["file": f, "dx": 0.0, "dy": 0.0])
        }
        let refB = binned(ref), refC = coarse(refB)
        var sum = ref.map { Int($0) }
        var used = 1, shifts: [(Int, Int)] = [], keptShares: [Double] = []
        let tile = 32
        for ex in extras {
            let exB = binned(ex), exC = coarse(exB)
            // where the frame sits against the first: coarse (up to 12 cells, ~96 photosites), then fine
            var bx = 0, by = 0, best = Float.greatestFiniteMagnitude
            for sy in -12...12 { for sx in -12...12 {
                let v = sad(refC, exC, cw, ch, sx, sy, 2, 13); if v < best { best = v; bx = sx; by = sy }
            } }
            var fx = bx * 4, fy = by * 4
            best = .greatestFiniteMagnitude
            let cx = fx, cy = fy
            for sy in (cy - 4)...(cy + 4) { for sx in (cx - 4)...(cx + 4) {
                let v = sad(refB, exB, bw, bh, sx, sy, 6, 60); if v < best { best = v; fx = sx; fy = sy }
            } }
            let ox = 2 * fx, oy = 2 * fy                           // even: the colour pattern stays in register
            var subX: Float = 0, subY: Float = 0
            if saveBurst {
                let s0 = ssd(refB, exB, bw, bh, fx, fy, 3, 60)
                subX = para(ssd(refB, exB, bw, bh, fx - 1, fy, 3, 60), s0, ssd(refB, exB, bw, bh, fx + 1, fy, 3, 60))
                subY = para(ssd(refB, exB, bw, bh, fx, fy - 1, 3, 60), s0, ssd(refB, exB, bw, bh, fx, fy + 1, 3, 60))
            }
            // tile by tile: how well it agrees with the first frame (1 agrees .. 0 moved there)
            let tx = (w + tile - 1) / tile, ty = (h + tile - 1) / tile
            var wt = [Float](repeating: 0, count: tx * ty)
            var kept = 0
            for j in 0..<ty { for i in 0..<tx {
                let x0 = i * tile, y0 = j * tile, x1 = min(x0 + tile, w), y1 = min(y0 + tile, h)
                let inside = x0 + ox >= 0 && y0 + oy >= 0 && x1 + ox <= w && y1 + oy <= h
                var d: Float = 0, m: Float = 0, n = 0
                if inside { for y in (y0 / 2)..<(y1 / 2) { for x in (x0 / 2)..<(x1 / 2) {
                    d += abs(refB[y * bw + x] - exB[(y + fy) * bw + (x + fx)]); m += refB[y * bw + x]; n += 1
                } } }
                let meanD = n > 0 ? d / Float(n) : .greatestFiniteMagnitude
                let meanL = n > 0 ? m / Float(n) : 0
                // shot noise grows with the light (~sqrt), plus a floor; four photosites are binned
                let allowed = 3 * (max(meanL, 0) * 2).squareRoot() + 0.004 * range * 4 + 0.04 * meanL
                // soft (Android 0.1.18): fully in below 70% of the allowance, out above it
                let v: Float = inside ? min(max((allowed - meanD) / (allowed * 0.3), 0), 1) : 0
                wt[j * tx + i] = v
                if v > 0.5 { kept += 1 }
            } }
            let tiles = tx * ty
            shifts.append((ox, oy)); keptShares.append(Double(kept) / Double(tiles))
            // the subject moved through much of the frame: leave this frame out entirely
            if Float(kept) < Float(tiles) * 0.85 {
                print(String(format: "[raw merge] a frame left out (only %d of %d tiles agree: movement)", kept, tiles))
                continue
            }
            // a tile that disagrees takes its neighbours' doubt too (no lone merged tile beside a moving edge)
            var wm = [Float](repeating: 0, count: tx * ty)
            for j in 0..<ty { for i in 0..<tx {
                var mn = wt[j * tx + i]
                for dj in -1...1 { for di in -1...1 {
                    let ii = i + di, jj = j + dj
                    if ii >= 0 && ii < tx && jj >= 0 && jj < ty { mn = min(mn, wt[jj * tx + ii] + 0.5) }
                } }
                wm[j * tx + i] = min(mn, wt[j * tx + i])
            } }
            // blended photosite by photosite, the tile weights interpolated between tile centres:
            // no block edges where merged meets single
            ref.withUnsafeBufferPointer { refP in ex.withUnsafeBufferPointer { exP in
                for y in 0..<h {
                    let gy = min(max((Float(y) + 0.5) / Float(tile) - 0.5, 0), Float(ty - 1))
                    let j0 = min(Int(gy), ty - 1), j1 = min(j0 + 1, ty - 1), fyw = gy - Float(j0)
                    let row = y * w, sy = y + oy
                    for x in 0..<w {
                        let gx = min(max((Float(x) + 0.5) / Float(tile) - 0.5, 0), Float(tx - 1))
                        let i0 = min(Int(gx), tx - 1), i1 = min(i0 + 1, tx - 1), fxw = gx - Float(i0)
                        let a0 = wm[j0 * tx + i0] + (wm[j0 * tx + i1] - wm[j0 * tx + i0]) * fxw
                        let a1 = wm[j1 * tx + i0] + (wm[j1 * tx + i1] - wm[j1 * tx + i0]) * fxw
                        let wgt = a0 + (a1 - a0) * fyw
                        let r = Float(refP[row + x])
                        let sx = x + ox
                        let e = wgt > 0 && sx >= 0 && sx < w && sy >= 0 && sy < h ? Float(exP[sy * w + sx]) : r
                        sum[row + x] += Int(r + (e - r) * wgt + 0.5)
                    }
                }
            } }
            if saveBurst {
                let f = base + ".f\(burstFrames.count).raw16"
                try writeRaw(ex, dir.appendingPathComponent(f))
                burstFrames.append(["file": f, "dx": Double(2 * (Float(fx) + subX)), "dy": Double(2 * (Float(fy) + subY)),
                                    "weights": wm.map { Double(Int($0 * 1000)) / 1000 }])
            }
            used += 1
            print(String(format: "[raw merge] frame shifted %d,%d photosites, %d of %d tiles agree", ox, oy, kept, tiles))
        }
        // back to 16 bits: the sum as it is when it fits (levels scaled), else the mean
        let keepSum = white * Float(used) <= 65535
        var out = [UInt16](repeating: 0, count: w * h)
        for i in 0..<(w * h) { out[i] = UInt16(min(keepSum ? sum[i] : (sum[i] + used / 2) / used, 65535)).littleEndian }
        try out.withUnsafeBytes { try Data($0).write(to: raw16) }
        if keepSum {
            meta["black"] = blackArr.prefix(4).map { $0 * Double(used) }
            meta["white"] = Double(white) * Double(used)
        }
        meta["mergedFrames"] = used
        if saveBurst && burstFrames.count > 1 {
            let tx = (w + tile - 1) / tile, ty = (h + tile - 1) / tile
            let j: [String: Any] = ["width": w, "height": h, "tile": tile, "tx": tx, "ty": ty, "frames": burstFrames,
                                    // a single frame's own levels (the negative's are scaled when the sum is kept)
                                    "black": Array(blackArr.prefix(4)), "white": Double(white)]
            try JSONSerialization.data(withJSONObject: j).write(to: dir.appendingPathComponent(base + ".burst.json"))
        }
        try JSONSerialization.data(withJSONObject: meta).write(to: metaURL)
        print("[raw merge] \(used) frames in \(Int(Date().timeIntervalSince(t0) * 1000)) ms (\(keepSum ? "sum kept" : "mean"))")
        return (used, shifts, keptShares)
    }
}
