import CoreGraphics
import Foundation

/// Dust as it really sits on glass (Android 0.1.9 DustSprites): specks with ragged outlines (a
/// wobbling radius, a bite or two taken out), mottled inside, some translucent flakes lighter in
/// the middle, a few fibres; soft at the very edge. Made once, small, drawn scaled and turned.
/// `dark`: as they lie on the glass; `white`: the same shapes as light specks printed in the film.
enum DustSprites {
    static let dark: [CGImage] = (0..<16).compactMap { make($0, white: false) }
    static let white: [CGImage] = (0..<16).compactMap { make($0, white: true) }

    /// Kotlin's Random isn't Swift's: a small seeded generator stands in (the shapes, not the
    /// exact pixels, are what carry over).
    private struct Rng {
        var s: UInt64
        init(_ seed: Int) { s = UInt64(bitPattern: Int64(seed)) &* 0x9E3779B97F4A7C15 &+ 1 }
        mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
        mutating func f() -> Float { Float(next() >> 40) / Float(1 << 24) }
        mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    }

    private static func make(_ seed: Int, white: Bool) -> CGImage? {
        let n = 64
        var rng = Rng(seed * 7919 + 13)
        var px = [UInt8](repeating: 0, count: n * n * 4)
        let fibre = seed % 6 == 5
        // the outline: a radius that wobbles with the angle
        let harm = 7
        let amp: [Float] = (0..<harm).map { k in k < 2 ? 0 : (0.10 + 0.12 * rng.f()) / pow(Float(k), 0.8) }
        let ph: [Float] = (0..<harm).map { _ in rng.f() * 6.2832 }
        let bites: [(Float, Float, Float)] = (0..<rng.int(3)).map { _ in (rng.f() * 6.2832, 0.25 + 0.2 * rng.f(), 0.25 + 0.25 * rng.f()) }
        let translucent = rng.f() < 0.35
        let stretch: Float = fibre ? 3.2 : 1 + 0.5 * rng.f()
        let tone = 40 + rng.int(30)
        let warm = rng.int(10)
        // value noise for the surface
        let g = 9
        let lat: [Float] = (0..<(g * g)).map { _ in rng.f() }
        func noise(_ x: Float, _ y: Float) -> Float {
            let fx = x * Float(g - 1), fy = y * Float(g - 1)
            let ix = min(max(Int(fx), 0), g - 2), iy = min(max(Int(fy), 0), g - 2)
            let tx = fx - Float(ix), ty = fy - Float(iy)
            let a = lat[iy * g + ix], b = lat[iy * g + ix + 1], c = lat[(iy + 1) * g + ix], d = lat[(iy + 1) * g + ix + 1]
            return (a + (b - a) * tx) + ((c + (d - c) * tx) - (a + (b - a) * tx)) * ty
        }
        for y in 0..<n { for x in 0..<n {
            let u = (Float(x) + 0.5) / Float(n) * 2 - 1, v = (Float(y) + 0.5) / Float(n) * 2 - 1
            let uu = u * stretch, vv = v
            let rho = (uu * uu + vv * vv).squareRoot() / 0.9 * (fibre ? 1 : 1.15)
            let th = atan2(vv, uu)
            var edge: Float = fibre ? 0.28 : 0.62
            for k in 2..<harm { edge += amp[k] * edge * sin(Float(k) * th + ph[k]) }
            for (ba, bw, bd) in bites {
                var dth = abs(th - ba); if dth > .pi { dth = 2 * .pi - dth }
                if dth < bw { edge *= 1 - bd * (1 - dth / bw) }
            }
            if fibre { edge *= 3.2 }                              // a fibre is thin across, long along
            let rr = fibre ? abs(vv) / 0.9 * 3.2 + max(0, abs(uu) / 0.9 - 2.6) * 3 : rho
            let e: Float = fibre ? 0.9 : edge
            let inside = min(max((e - rr) / 0.07 + 0.5, 0), 1)
            if inside <= 0 { continue }
            let tex = 0.55 + 0.45 * noise(Float(x) / Float(n), Float(y) / Float(n)) + 0.15 * (rng.f() - 0.5)
            var a = inside * min(max(tex, 0), 1)
            if translucent { a *= 0.45 + 0.55 * min(max(rr / e, 0), 1) }
            let l = min(max(tone + Int(30 * (1 - tex)), 0), 255)
            let rgb: (Float, Float, Float) = white ? (235, 235, 235) : (Float(min(l + warm, 255)), Float(l), Float(max(l - warm / 2, 0)))
            let i = (y * n + x) * 4
            // premultiplied, as Core Graphics keeps it
            px[i] = UInt8(rgb.0 * a); px[i + 1] = UInt8(rgb.1 * a); px[i + 2] = UInt8(rgb.2 * a); px[i + 3] = UInt8(min(max(a * 255, 0), 255))
        } }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
