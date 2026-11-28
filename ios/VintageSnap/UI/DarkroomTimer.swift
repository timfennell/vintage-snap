import CoreText
import SwiftUI

/// A darkroom timer in the dark (Android 0.1.11 DarkroomTimer, an original dial, the look Tim
/// matched to his photos of a real one at night): dim, slightly yellow-green figures 0 to 55, a
/// dot for every second and a bar every five, stamped on (the ink denser at each mark's rim, the
/// edges finely uneven, a pinhole here and there, the phosphor's crystals under the loupe), sharp
/// however close the loupe goes, with almost no glow; the face near-black, no bezel or sheen (in
/// the dark they aren't seen). Two hands painted along their length, the metal unseen: the short
/// one the minutes left (straight up under a minute), the long one the seconds, wound to how long
/// a development is expected to take and counting back down to 0 as the frame develops.
///
/// Two layers each for the dial and the hands: the painted surface, rendered at the size it is
/// seen (the loupe's zoom included; in the background, the nearest size meanwhile), and the glow,
/// soft by nature, rendered small and added on top. Only the hands turn each frame.
enum DarkroomTimer {
    /// The near-black a developing frame shows on the light table.
    static let frameBlack = Color(red: 0x02 / 255, green: 0x03 / 255, blue: 0x02 / 255)
    // lume: a dim, saturated green, as a phone photographs the paint in the dark
    private static let LR: Float = 0.23, LG: Float = 0.56, LB: Float = 0.19
    private static let glowN = 256
    private static let sizes = [192, 384, 768, 1536]

    private struct Hand { let len: CGFloat, width: CGFloat, tail: CGFloat, seed: Int }
    private static let minuteHand = Hand(len: 0.58, width: 0.075, tail: 0.10, seed: 11)
    private static let secondHand = Hand(len: 0.84, width: 0.05, tail: 0.16, seed: 23)

    private struct Set3 { let dial: CGImage, minute: CGImage, second: CGImage }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var sharp: [Int: Set3] = [:]
    nonisolated(unsafe) private static var glows: Set3?
    nonisolated(unsafe) private static var pending = Set<Int>()
    private static let worker = DispatchQueue(label: "app.vintagesnap.darkroom-timer", qos: .utility)

    /// Seconds left for a development started at `start`, expected to take `set` seconds.
    static func remaining(start: Date, set: Float, now: Date) -> Float { max(set - Float(now.timeIntervalSince(start)), 0) }

    /// The surfaces for a dial `px` pixels across on screen (the right size if made, else the
    /// nearest there is) and the glows; nil until the first are rendered.
    private static func layers(_ px: CGFloat) -> (Set3, Set3)? {
        let n = sizes.first { CGFloat($0) >= px } ?? sizes.last!
        lock.lock(); defer { lock.unlock() }
        if glows == nil, pending.insert(-1).inserted {
            worker.async {
                let g = Set3(dial: glow(painted(dialLume(glowN), glowN, seed: 7), glowN, faceLight: true),
                             minute: glow(painted(handLume(glowN, minuteHand), glowN, seed: minuteHand.seed), glowN, faceLight: false),
                             second: glow(painted(handLume(glowN, secondHand), glowN, seed: secondHand.seed), glowN, faceLight: false))
                lock.lock(); glows = g; lock.unlock()
            }
        }
        if sharp[n] == nil, pending.insert(n).inserted {
            worker.async {
                let s = Set3(dial: dialCore(n), minute: handCore(n, minuteHand), second: handCore(n, secondHand))
                lock.lock()
                sharp[n] = s
                // keep the two nearest the size in use
                while sharp.count > 2, let far = sharp.keys.max(by: { abs($0 - n) < abs($1 - n) }) { sharp[far] = nil }
                pending.remove(n)
                lock.unlock()
            }
        }
        guard let g = glows, let have = sharp[n] ?? sharp.min(by: { abs($0.key - n) < abs($1.key - n) })?.value else { return nil }
        return (have, g)
    }

    /// The timer in a circle at `c`, radius `r` (points). `pixelsPerPoint`: the screen's scale
    /// times any magnification (the loupe), so the paint is rendered sharp enough for it.
    static func draw(_ ctx: inout GraphicsContext, c: CGPoint, r: CGFloat, remaining: Float, set: Float, now: Date, pixelsPerPoint: CGFloat = 3) {
        let rect = CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r)
        var g = ctx
        g.translateBy(x: c.x, y: c.y)
        guard let (core, glow) = layers(2 * r * pixelsPerPoint) else {
            g.fill(Path(ellipseIn: rect), with: .color(Color(red: 0.016, green: 0.024, blue: 0.02))); return
        }
        let breathe = 0.93 + 0.07 * sin(now.timeIntervalSinceReferenceDate * 1000 / 900)
        g.draw(Image(decorative: core.dial, scale: 1), in: rect)
        var add = g; add.blendMode = .plusLighter; add.opacity = breathe
        add.draw(Image(decorative: glow.dial, scale: 1), in: rect)
        // three painted marks on the case by the switch, at the lower right: a crooked little row
        var marks = g
        marks.addFilter(.blur(radius: max(r * 0.006, 0.3)))
        marks.opacity = 235 / 255 * breathe
        let markColour = Color(red: Double(LR) * 0.9, green: Double(LG) * 0.9, blue: Double(LB) * 0.9)
        for (dx, dy, a) in [(0.70, 0.905, 18.0), (0.825, 0.85, 24.0), (0.95, 0.91, 14.0)] {
            var m = marks
            m.translateBy(x: dx * r, y: dy * r); m.rotate(by: .degrees(a))
            let h = r * 0.026
            m.fill(Path(CGRect(x: -h, y: -h, width: 2 * h, height: 2 * h)), with: .color(markColour))
        }
        let left = max(remaining, 0)
        for (s, cImg, gImg) in [((left / 60).truncatingRemainder(dividingBy: 60), core.minute, glow.minute),
                                (left.truncatingRemainder(dividingBy: 60), core.second, glow.second)] {
            var h = g
            h.rotate(by: .degrees(Double(s / 60 * 360)))
            h.draw(Image(decorative: cImg, scale: 1), in: rect)
            var ha = h; ha.blendMode = .plusLighter; ha.opacity = breathe
            ha.draw(Image(decorative: gImg, scale: 1), in: rect)
        }
        // the knob at the centre: unpainted, so as dark as the face
        g.fill(Path(ellipseIn: CGRect(x: -r * 0.075, y: -r * 0.075, width: r * 0.15, height: r * 0.15)),
               with: .color(Color(red: 1 / 255, green: 2 / 255, blue: 1 / 255)))
    }

    // MARK: the shapes

    /// Coverage of what `draw` paints at `n` pixels (white on nothing), y down, centre c, radius r.
    private static func mask(_ n: Int, _ draw: (CGContext, CGFloat, CGFloat) -> Void) -> [Float] {
        var bytes = [UInt8](repeating: 0, count: n * n)
        bytes.withUnsafeMutableBytes { p in
            guard let cg = CGContext(data: p.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            cg.translateBy(x: 0, y: CGFloat(n)); cg.scaleBy(x: 1, y: -1)          // y down, as Android's canvas
            cg.setFillColor(gray: 1, alpha: 1); cg.setStrokeColor(gray: 1, alpha: 1)
            draw(cg, CGFloat(n) / 2, CGFloat(n) / 2 * 0.96)
        }
        return bytes.map { Float($0) / 255 }
    }

    private static func dialLume(_ n: Int) -> [Float] {
        mask(n) { cg, c, r in
            func at(_ s: CGFloat, _ rad: CGFloat) -> CGPoint { CGPoint(x: c + rad * sin(s / 60 * 2 * .pi), y: c - rad * cos(s / 60 * 2 * .pi)) }
            cg.setLineCap(.butt)
            for s in 0..<60 {
                if s % 5 == 0 {
                    cg.setLineWidth(r * 0.044)
                    cg.move(to: at(CGFloat(s), r)); cg.addLine(to: at(CGFloat(s), r * 0.89)); cg.strokePath()
                } else {
                    let d = at(CGFloat(s), r * 0.95)
                    cg.saveGState(); cg.translateBy(x: d.x, y: d.y); cg.rotate(by: CGFloat(s) * 6 * .pi / 180)
                    cg.addPath(CGPath(roundedRect: CGRect(x: -r * 0.017, y: -r * 0.02, width: r * 0.034, height: r * 0.04),
                                      cornerWidth: r * 0.004, cornerHeight: r * 0.004, transform: nil))
                    cg.fillPath(); cg.restoreGState()
                }
            }
            // the figures: a bold sans, a little tight, centred on their places
            let size = r * 0.22
            let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
            for s in stride(from: 0, to: 60, by: 5) {
                let attr = NSAttributedString(string: "\(s)", attributes: [kCTFontAttributeName as NSAttributedString.Key: font,
                                                                         kCTKernAttributeName as NSAttributedString.Key: -0.05 * size,
                                                                         kCTForegroundColorFromContextAttributeName as NSAttributedString.Key: true])
                let line = CTLineCreateWithAttributedString(attr)
                let w = CTLineGetTypographicBounds(line, nil, nil, nil)
                let p = at(CGFloat(s), r * 0.745)
                cg.saveGState()
                cg.textMatrix = .identity
                cg.translateBy(x: p.x - w / 2, y: p.y + r * 0.08); cg.scaleBy(x: 1, y: -1)   // upright in the y-down context
                cg.textPosition = .zero
                CTLineDraw(line, cg)
                cg.restoreGState()
            }
        }
    }

    /// The paint on a hand: nearly its whole length, tapering toward the tip.
    private static func handLume(_ n: Int, _ h: Hand) -> [Float] {
        mask(n) { cg, c, r in
            let w0 = r * h.width * 0.78, w1 = r * h.width * 0.48
            let y0 = c - r * h.len * 0.14, y1 = c - r * h.len * 0.965
            cg.move(to: CGPoint(x: c - w0 / 2, y: y0)); cg.addLine(to: CGPoint(x: c - w1 / 2, y: y1))
            cg.addQuadCurve(to: CGPoint(x: c + w1 / 2, y: y1), control: CGPoint(x: c, y: y1 - w1 * 0.6))
            cg.addLine(to: CGPoint(x: c + w0 / 2, y: y0))
            cg.addQuadCurve(to: CGPoint(x: c - w0 / 2, y: y0), control: CGPoint(x: c, y: y0 + w0 * 0.5))
            cg.closePath(); cg.fillPath()
        }
    }

    private static func handMetal(_ n: Int, _ h: Hand) -> [Float] {
        mask(n) { cg, c, r in
            cg.setLineCap(.round); cg.setLineWidth(r * h.width)
            cg.move(to: CGPoint(x: c, y: c + r * h.tail)); cg.addLine(to: CGPoint(x: c, y: c - r * h.len)); cg.strokePath()
            cg.fillEllipse(in: CGRect(x: c - r * 0.085, y: c - r * 0.085, width: r * 0.17, height: r * 0.17))
        }
    }

    // MARK: the paint

    /// Seeded floats, stable per seed.
    private struct Rng {
        var s: UInt64
        init(_ seed: Int) { s = UInt64(bitPattern: Int64(seed)) &* 0x9E3779B97F4A7C15 &+ 0x2545F4914F6CDD1D }
        mutating func f() -> Float { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Float(s >> 40) / Float(1 << 24) }
    }

    /// Smooth noise on a `g`-cell lattice, the same pattern at any resolution (it's in dial units).
    private struct Noise {
        let g: Int, lat: [Float]
        init(_ seed: Int, _ g: Int) { var r = Rng(seed); self.g = g; lat = (0..<(g * g)).map { _ in r.f() } }
        func at(_ u: Float, _ v: Float) -> Float {
            let fx = u * Float(g - 1), fy = v * Float(g - 1)
            let ix = min(max(Int(fx), 0), g - 2), iy = min(max(Int(fy), 0), g - 2)
            let tx = fx - Float(ix), ty = fy - Float(iy)
            let tx2 = tx * tx * (3 - 2 * tx), ty2 = ty * ty * (3 - 2 * ty)
            let p = lat[iy * g + ix], q = lat[iy * g + ix + 1], r = lat[(iy + 1) * g + ix], s = lat[(iy + 1) * g + ix + 1]
            return (p + (q - p) * tx2) + ((r + (s - r) * tx2) - (p + (q - p) * tx2)) * ty2
        }
    }

    /// Stamped on, as the paint of these dials is: the ink a touch denser at each mark's rim, the
    /// edges finely uneven, a pinhole here and there, darker blotches, the glow varying gently
    /// across the dial, the phosphor's crystals under the loupe. Fixed to the dial, not the pixels.
    private static func painted(_ src: [Float], _ n: Int, seed: Int) -> [Float] {
        var a = src
        let lo = Noise(seed, 18), mid = Noise(seed + 1, 110), blot = Noise(seed + 5, 170)
        let edgeN = Noise(seed + 2, 520), charge = Noise(seed + 3, 5), pin = Noise(seed + 4, 900)
        let near = blur(a, n, max(1, n / 380))                       // how far inside a mark (its rim, where the ink gathers)
        let cells: Float = 1400                                       // phosphor crystals, in dial units
        for y in 0..<n { for x in 0..<n {
            let i = y * n + x, v = a[i]
            if v <= 0 { continue }
            let u = (Float(x) + 0.5) / Float(n), w = (Float(y) + 0.5) / Float(n)
            // the edge: sharpened a little and nudged in or out by the stamp's fine unevenness
            var e = v < 0.999 ? min(max((v - 0.5) * 1.8 + 0.5 + (edgeN.at(u, w) - 0.5) * 0.55, 0), 1) : v
            // the rim of each mark a little denser (brighter)
            let rimBoost: Float = 1 + 0.16 * min(max((1 - near[i]) / 0.45, 0), 1) * (v > 0.5 ? 1 : 0)
            // mottled: broad unevenness, darker blotches, fine speckle
            let bl = blot.at(u, w)
            let density = (0.84 + 0.16 * lo.at(u, w) + 0.22 * (mid.at(u, w) - 0.5)) * (bl < 0.32 ? 0.72 + bl * 0.85 : 1)
            // a pinhole now and then
            let ph = pin.at(u, w)
            if ph > 0.88 { e *= min(max(1 - (ph - 0.88) * 6, 0.25), 1) }
            // the crystals: each cell its own brightness, rarely a bright one (32-bit hash, as Android's)
            let cx = Int32(truncatingIfNeeded: Int(u * cells)), cy = Int32(truncatingIfNeeded: Int(w * cells))
            var h = (cx &* 73856093) ^ (cy &* 19349663) ^ (Int32(truncatingIfNeeded: seed) &* 83492791)
            h ^= Int32(bitPattern: UInt32(bitPattern: h) >> 13); h = h &* 0x5bd1e995; h ^= Int32(bitPattern: UInt32(bitPattern: h) >> 15)
            let hv = Float(h & 0xFFFF) / 65535
            let grain = 0.80 + 0.34 * hv + (hv > 0.99 ? 0.25 : 0)
            a[i] = e * density * rimBoost * grain * (0.88 + 0.20 * charge.at(u, w))
        } }
        return a
    }

    /// A separable box blur, three passes (close to a Gaussian) of radius `rad` pixels.
    private static func blur(_ src: [Float], _ n: Int, _ rad: Int) -> [Float] {
        if rad < 1 { return src }
        var a = src, t = [Float](repeating: 0, count: n * n)
        let k = 1 / Float(2 * rad + 1)
        for _ in 0..<3 {
            for y in 0..<n {
                let row = y * n
                var s: Float = 0
                for x in -rad...rad { s += a[row + min(max(x, 0), n - 1)] }
                for x in 0..<n { t[row + x] = s * k; s += a[row + min(x + rad + 1, n - 1)] - a[row + max(x - rad, 0)] }
            }
            for x in 0..<n {
                var s: Float = 0
                for y in -rad...rad { s += t[min(max(y, 0), n - 1) * n + x] }
                for y in 0..<n { a[y * n + x] = s * k; s += t[min(y + rad + 1, n - 1) * n + x] - t[max(y - rad, 0) * n + x] }
            }
        }
        return a
    }

    /// Premultiplied RGBA floats to an image.
    private static func image(_ n: Int, _ px: [Float]) -> CGImage {
        let bytes = px.map { UInt8(min(max($0, 0), 1) * 255) }
        return CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }

    /// The dial's surface: the near-black face (a fine grain, its edge just seen) and the paint, sharp.
    private static func dialCore(_ n: Int) -> CGImage {
        let lume = blur(painted(dialLume(n), n, seed: 7), n, n / 420)   // a lens's softness at the paint's edges
        var rng = Rng(99)
        let c = Float(n) / 2, rr = Float(n) / 2 * 0.985
        var px = [Float](repeating: 0, count: n * n * 4)
        for y in 0..<n { for x in 0..<n {
            let i = y * n + x
            let d = hypot(Float(x) + 0.5 - c, Float(y) + 0.5 - c) / rr
            let disc = min(max(1 - (d - 1) * Float(n) * 0.5, 0), 1)       // the face's edge, anti-aliased
            if disc <= 0 { continue }
            let grain = (rng.f() - 0.5) * 0.03 * 0.6, f: Float = 0.006, v = lume[i]
            px[i * 4] = (v * LR + f * 0.6 + grain) * disc; px[i * 4 + 1] = (v * LG + f + grain) * disc
            px[i * 4 + 2] = (v * LB + f * 0.8 + grain) * disc; px[i * 4 + 3] = disc
        } }
        return image(n, px)
    }

    /// A hand's surface, pointing up (turned when drawn): unseen dark metal, painted along its length.
    private static func handCore(_ n: Int, _ h: Hand) -> CGImage {
        var lume = blur(painted(handLume(n, h), n, seed: h.seed), n, n / 420)
        // streaks along the hand, where the paint was brushed down it
        let streak = Noise(h.seed + 9, 420)
        for y in 0..<n { for x in 0..<n {
            let i = y * n + x
            if lume[i] > 0 { lume[i] *= 0.80 + 0.32 * streak.at((Float(x) + 0.5) / Float(n), (Float(y) + 0.5) / Float(n) * 0.06) }
        } }
        let metal = handMetal(n, h)
        var px = [Float](repeating: 0, count: n * n * 4)
        for i in 0..<(n * n) {
            let m = metal[i]
            if m <= 0 { continue }
            let v = lume[i], k = 1 - v
            // unpainted metal is as dark as the face: unseen, except where it covers the paint
            px[i * 4] = (v * LR + 0.0036 * k) * m; px[i * 4 + 1] = (v * LG + 0.006 * k) * m
            px[i * 4 + 2] = (v * LB + 0.0048 * k) * m; px[i * 4 + 3] = m
        }
        return image(n, px)
    }

    /// The glow, soft by nature (small, scaled up): a tight halo and a wide spill, added onto the surface.
    private static func glow(_ lume: [Float], _ n: Int, faceLight: Bool) -> CGImage {
        let halo = blur(lume, n, max(1, n / 70)), wide = blur(lume, n, max(2, n / 14))
        var px = [Float](repeating: 0, count: n * n * 4)
        for i in 0..<(n * n) {
            let e = halo[i] * 0.07 + wide[i] * (faceLight ? 0.02 : 0.012)
            px[i * 4] = e * LR; px[i * 4 + 1] = e * LG; px[i * 4 + 2] = e * LB; px[i * 4 + 3] = 1
        }
        return image(n, px)
    }
}

/// The timer on its own: the deck's latest-print box while the frame develops, seen a little from
/// one side, as a timer on a shelf is.
struct DarkroomTimerView: View {
    let start: Date
    let set: Float
    @Environment(\.displayScale) private var displayScale
    var body: some View {
        TimelineView(.animation) { tl in
            Canvas { ctx, size in
                DarkroomTimer.draw(&ctx, c: CGPoint(x: size.width / 2, y: size.height / 2), r: min(size.width, size.height) / 2 * 0.96,
                                   remaining: DarkroomTimer.remaining(start: start, set: set, now: tl.date), set: set, now: tl.date,
                                   pixelsPerPoint: displayScale)
            }
        }
        .rotation3DEffect(.degrees(6), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
        .rotation3DEffect(.degrees(-4), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
    }
}
