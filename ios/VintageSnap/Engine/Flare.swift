import Foundation
import Metal

/// A light found in the picture: where (px), how big (px), its light (sum of linear rgb), its blur (px).
struct LightSource {
    var x: Float, y: Float, radius: Float
    var energy: SIMD3<Float>
    var blur: Float
    var pixels: Int
    var luma: Float { 0.2126 * energy.x + 0.7152 * energy.y + 0.0722 * energy.z }
}

/// Finding the lights (the lights kernel's tiles, joined) and the flare rows the flare kernel
/// reads (Android engine/Flare.kt: Vintage Click's Flare.uniforms, with the lights found in
/// the photo instead of placed in a scene).
enum Flare {
    static let maxLights = 8
    static let rowCount = 4 + 3 * maxLights + 1      // lens, filter, 3 per light, the leak row

    private struct LightsParams { var threshold: Float; var srgb: Int32 }

    /// The lights in a texture (rgb linear, or sRGB when `srgb`): tile energies above the threshold, joined.
    static func find(in tex: MTLTexture, srgb: Bool = false, threshold: Float = 0.9) -> [LightSource] {
        let gpu = GPU.shared
        let tw = (tex.width + 15) / 16, th = (tex.height + 15) / 16
        let e = gpu.texture(tw, th, .rgba32Float), w = gpu.texture(tw, th, .rgba32Float)
        var p = LightsParams(threshold: threshold, srgb: srgb ? 1 : 0)
        let cb = gpu.queue.makeCommandBuffer()!
        let enc = cb.makeComputeCommandEncoder()!
        enc.setTexture(tex, index: 0); enc.setTexture(e, index: 1); enc.setTexture(w, index: 2)
        enc.setBytes(&p, length: MemoryLayout<LightsParams>.stride, index: 0)
        gpu.dispatch(enc, gpu.kernel("lights"), tw, th)
        enc.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        func read(_ t: MTLTexture) -> [Float] {
            var f = [Float](repeating: 0, count: tw * th * 4)
            f.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: tw * 16, from: MTLRegionMake2D(0, 0, tw, th), mipmapLevel: 0) }
            return f
        }
        return join(tw, th, read(e), read(w))
    }

    /// Joins bright tiles (8-neighbours) into lights; the `maxLights` brightest.
    static func join(_ tw: Int, _ th: Int, _ energy: [Float], _ where_: [Float]) -> [LightSource] {
        var seen = [Bool](repeating: false, count: tw * th)
        var out: [LightSource] = []
        var stack: [Int] = []
        for start in 0..<(tw * th) {
            if seen[start] || energy[4 * start + 3] <= 0 { continue }
            var r = 0.0, g = 0.0, b = 0.0, n = 0.0, sx = 0.0, sy = 0.0, sc = 0.0, se = 0.0
            stack.append(start); seen[start] = true
            while let i = stack.popLast() {
                r += Double(energy[4 * i]); g += Double(energy[4 * i + 1]); b += Double(energy[4 * i + 2]); n += Double(energy[4 * i + 3])
                sx += Double(where_[4 * i]); sy += Double(where_[4 * i + 1]); sc += Double(where_[4 * i + 2]); se += Double(where_[4 * i + 3])
                let x = i % tw, y = i / tw
                for dy in -1...1 { for dx in -1...1 {
                    let nx = x + dx, ny = y + dy
                    if nx < 0 || ny < 0 || nx >= tw || ny >= th { continue }
                    let j = ny * tw + nx
                    if !seen[j] && energy[4 * j + 3] > 0 { seen[j] = true; stack.append(j) }
                } }
            }
            if se <= 0 || n < 2 { continue }
            out.append(LightSource(x: Float(sx / se), y: Float(sy / se), radius: Float((n / .pi).squareRoot()),
                                   energy: SIMD3(Float(r), Float(g), Float(b)), blur: Float(sc / se), pixels: Int(n)))
        }
        return Array(out.sorted { $0.luma > $1.luma }.prefix(maxLights))
    }

    private static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t)
    }

    /// FNV-1a of the lens's name (UTF-8), 0...9999, as Android's seedOf.
    static func seed(_ l: Lens) -> Int {
        var h = Int32(bitPattern: 2166136261)
        for c in l.name.utf8 { h = (h ^ Int32(c)) &* 16777619 }
        return Int(UInt32(bitPattern: h) % 10000)
    }

    /// The bag shelf a lens sits on (Android's Lens.collection).
    static func collection(_ l: Lens) -> String {
        lensCollections.first { $0.lenses.contains { $0.name == l.name } }?.name ?? ""
    }

    /// Older and odd optics are single-coated: brighter, more colourful ghosts.
    static func singleCoated(_ l: Lens) -> Bool {
        ["Exotic", "Toys & Mods", "Screw-Mount Classics"].contains(collection(l)) ||
            ["Petzval", "Hoga", "Solnce", "Triplan", "f/0.95 Dream", "Noctar"].contains { l.name.contains($0) }
    }

    /// How prone each lens is to flare, after the real lens it plays (Tim's table, Android Flare.flareProne).
    static func flareProne(_ l: Lens) -> Float {
        let byName: [(String, Float)] = [
            ("Solnce", 2.2), ("f/0.95 Dream", 2.0), ("Triplan", 1.8), ("Noctar", 2.2), ("Summilar 50mm", 1.8),
            ("Summilar 75mm", 1.5), ("Summax 35mm", 1.2), ("Petzval", 1.8), ("Imago", 1.5), ("Apollo", 1.5),
            ("Fisheye", 1.5), ("Kor 13mm", 1.3), ("Reflex", 0.8), ("200mm f/2 White", 0.6), ("Nocturne", 1.0),
            ("Kor 85mm f/1.4", 0.9), ("135mm f/2 DC", 0.9), ("Elmarit 90mm", 0.9), ("Tele-Elmax", 0.8),
        ]
        if let v = byName.first(where: { l.name.contains($0.0) })?.1 { return v }
        switch collection(l) {
        case "Field Assignment", "Macro": return 0.7
        case "Screw-Mount Classics": return 1.6
        case "Toys & Mods": return 1.4
        case "Exotic": return 1.3
        default: return 1
        }
    }
    /// Dust and cleaning marks: every lens some, the old, rare and home-made more.
    static func dustGrade(_ l: Lens) -> Int {
        switch collection(l) { case "Toys & Mods": return 3; case "Exotic", "Screw-Mount Classics", "Bokeh Monsters": return 2; default: return 1 }
    }
    /// Seed bubbles in the glass: the old Soviet and Jena lenses'.
    static func bubbles(_ l: Lens) -> Bool { ["Krasnogorsk", "Leningrad", "Jena"].contains { l.name.hasPrefix($0) } }

    /// The rows the flare kernel reads (see Flare.metal). `gain`: how much of a light's light
    /// reaches the flare (1 for RAW; JPEG highlights are clipped, ~3).
    static func rows(_ lights: [LightSource], w: Int, h: Int, lens: Lens, fNumber: Float, filter: LensFilter,
                     tiltDeg: SIMD2<Float>, gain: Float, sceneKey: Float = 0.12) -> [SIMD4<Float>] {
        var f = [SIMD4<Float>](repeating: .zero, count: rowCount)
        let sd = seed(lens)
        let diag = hypot(Float(w), Float(h)), npx = Float(w) * Float(h)
        let key = max(sceneKey, 1e-3)
        f[0] = SIMD4(Float(lights.count), Float(lens.blades), lens.bladeRotation, min(1, lens.maxAperture / fNumber))
        f[1] = SIMD4(singleCoated(lens) ? 1 : 0, Float(sd) + 10000 * Float(dustGrade(lens)) + (bubbles(lens) ? 40000 : 0),
                     lens.obstruction, lens.squeeze)
        f[2] = SIMD4(0.5, 0.5, 0.008 + lens.lateralCA * 4,
                     0.15 + (abs(lens.curvatureRadial) + abs(lens.curvatureTangential)) * 0.6 + abs(lens.sphericalAberration) * 0.3)
        // Each light judged against the scene (Android 0.1.6): how many stops it stands above the
        // scene's key. A clipped face is estimated that way too (a small source 12 stops above the
        // key, a big bright area 9), so a lamp in a dim room flares harder than the same clip in
        // daylight. Ghost chains need the light to stand out (3 to 6.5 stops) and to be compact.
        struct Judged { let hot: Float, ghost: Float, score: Float }
        let judged: [Judged] = lights.map { s in
            let perPx = max(s.luma / Float(max(s.pixels, 1)), 1e-4)
            let area = Float(s.pixels) / npx
            let clippedStops = 12 + (9 - 12) * smoothstep(0.004, 0.06, area)
            let radiance = perPx < 0.85 ? perPx : max(perPx, key * pow(2, clippedStops))
            let stops = log2(radiance / key)
            let stand = smoothstep(3, 6.5, stops), compact = 1 - smoothstep(0.03, 0.10, area)
            let u = s.x / Float(w), v = s.y / Float(h)
            let fade = 1 - smoothstep(0.2, 0.6, max(max(-u, u - 1), max(-v, v - 1)))
            return Judged(hot: radiance / perPx, ghost: stand * compact, score: stand * compact * s.luma * (radiance / perPx) * fade)
        }
        // only the two strongest throw ghost chains; the second by how it compares with the first,
        // both a little less when two are at it; the rest keep their glare and starburst
        let ranked = Array(judged.indices.sorted { judged[$0].score > judged[$1].score }.filter { judged[$0].ghost > 0.01 }.prefix(2))
        var ghostW = [Float](repeating: 0, count: lights.count)
        for (r, i) in ranked.enumerated() {
            ghostW[i] = judged[i].ghost * (r == 0 ? 1 : min((judged[i].score / max(judged[ranked[0]].score, 1e-6)).squareRoot(), 1))
        }
        if ranked.count == 2 { for i in ranked { ghostW[i] /= 1.3 } }
        f[3] = SIMD4(filter.group == "none" ? 0 : 1, Float(ranked.count), 0, 0)
        for (i, s) in lights.enumerated() {
            let k = gain * lens.flareBoost * flareProne(lens) * judged[i].hot / npx
            let u = s.x / Float(w), v = s.y / Float(h)
            let fade = 1 - smoothstep(0.2, 0.6, max(max(-u, u - 1), max(-v, v - 1)))
            f[4 + 3 * i] = SIMD4(u, v, s.radius / diag, fade)
            f[5 + 3 * i] = SIMD4(s.energy * k, s.blur / diag)
            f[6 + 3 * i] = SIMD4(ghostW[i], 0, 0, 0)
        }
        // A loose lens's leak: the gap opens on the side it is rocked away from.
        if lens.leak > 0 {
            var reach: Float = 0
            if case .tilt(let d) = lens.movement { reach = d }
            let t = hypot(tiltDeg.x, tiltDeg.y)
            let open = reach > 0 ? min(1, t / reach) : 0
            let dx = t > 1e-3 ? tiltDeg.x / t * open : 0
            let dy = t > 1e-3 ? -tiltDeg.y / t * open : 0
            f[rowCount - 1] = SIMD4(lens.leak * (0.35 + 0.65 * open), dx, dy, Float(sd % 1000))
        }
        return f
    }
}
