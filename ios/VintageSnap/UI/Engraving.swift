import CoreText
import SwiftUI

/// A figure as a lens barrel has it (Android 0.1.14 Engraving): cut into the metal and filled with
/// enamel. The cut's upper wall in shadow, a catch-light along its lower lip, the dark groove (a
/// little wider than the enamel), and the enamel in it with a faint gloss, chipped here and there
/// (the groove showing through), one figure in five much more worn. Rendered once, cached.
enum Engraving {
    nonisolated(unsafe) private static var cache: [String: CGImage] = [:]

    /// `typeface`: the maker's (Android's names: sans-serif, -medium, -condensed, -black, serif);
    /// `engraved` false: printed (moulded plastic rings), the ink alone.
    static func image(_ text: String, colour: Color.Resolved, scale: CGFloat, seed: Int, typeface: String = "sans-serif", engraved: Bool = true) -> CGImage? {
        let key = "\(text)|\(colour.red),\(colour.green),\(colour.blue)|\(scale)|\(seed)|\(typeface)|\(engraved)"
        if let c = cache[key] { return c }
        let img = render(text, colour, scale, seed, typeface, engraved)
        cache[key] = img
        return img
    }

    private struct Rng {
        var s: UInt64
        init(_ seed: Int) { s = UInt64(bitPattern: Int64(seed)) &* 0x9E3779B97F4A7C15 &+ 0x2545F4914F6CDD1D }
        mutating func f() -> CGFloat { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return CGFloat(s >> 40) / CGFloat(1 << 24) }
    }

    static func font(_ typeface: String, _ size: CGFloat) -> CTFont {
        switch typeface {
        case "serif": return CTFontCreateWithName("Georgia-Bold" as CFString, size, nil)
        case "sans-serif-condensed": return CTFontCreateWithName("HelveticaNeue-CondensedBold" as CFString, size, nil)
        case "sans-serif-black": return CTFontCreateWithName("HelveticaNeue-CondensedBlack" as CFString, size, nil)
        case "sans-serif-medium": return CTFontCreateWithName("HelveticaNeue-Medium" as CFString, size, nil)
        default: return CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)!
        }
    }

    private static func render(_ text: String, _ c: Color.Resolved, _ d: CGFloat, _ seed: Int, _ typeface: String, _ engraved: Bool) -> CGImage? {
        var rng = Rng(seed)
        let font = Self.font(typeface, 15 * d)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            kCTFontAttributeName as NSAttributedString.Key: font,
            kCTForegroundColorFromContextAttributeName as NSAttributedString.Key: true]))
        let b = CTLineGetImageBounds(line, nil)
        let pad = 3 * d
        let w = max(Int(b.width + 2 * pad), 2), h = max(Int(b.height + 2 * pad), 2)
        // the baseline origin in a y-up context, so the ink sits pad from each edge
        let ox = pad - b.minX, oy = pad - b.minY
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        func ctx() -> CGContext { CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)! }
        func draw(_ cg: CGContext, _ dy: CGFloat, mode: CGTextDrawingMode = .fill, width: CGFloat = 0) {
            cg.textMatrix = .identity
            cg.setTextDrawingMode(mode); cg.setLineWidth(width); cg.setLineJoin(.round)
            cg.textPosition = CGPoint(x: ox, y: oy - dy)          // dy: down on screen
            CTLineDraw(line, cg)
        }
        let out = ctx()
        let o = 0.75 * d
        if !engraved {
            // printed on moulded plastic: the ink alone, a hair soft
            out.setFillColor(red: CGFloat(c.red), green: CGFloat(c.green), blue: CGFloat(c.blue), alpha: 0.95); draw(out, 0)
            return out.makeImage()
        }
        // the lower lip catching the light, then the cut's shadowed upper wall, then the groove
        out.setFillColor(red: 1, green: 245 / 255, blue: 230 / 255, alpha: 46 / 255); draw(out, o)
        out.setFillColor(red: 0, green: 0, blue: 0, alpha: 230 / 255); draw(out, -o * 0.8)
        out.setFillColor(red: 10 / 255, green: 9 / 255, blue: 8 / 255, alpha: 1); out.setStrokeColor(red: 10 / 255, green: 9 / 255, blue: 8 / 255, alpha: 1)
        draw(out, 0, mode: .fillStroke, width: 0.9 * d)
        // the enamel, on its own layer so its chips show the groove beneath
        let en = ctx()
        en.setFillColor(red: CGFloat(c.red) * 235 / 255, green: CGFloat(c.green) * 235 / 255, blue: CGFloat(c.blue) * 235 / 255, alpha: 1)
        draw(en, o * 0.15)
        // a hair inside the cut: the fill doesn't quite reach the edges
        en.setBlendMode(.destinationOut); en.setStrokeColor(gray: 0, alpha: 1)
        draw(en, o * 0.15, mode: .stroke, width: 0.35 * d)
        // chips and wear: small irregular bites out of the enamel; one figure in five much more worn
        let worn = rng.f() < 0.2
        let chips = Int(CGFloat(worn ? 14 : 4) * (b.width / (12 * d))) + Int(rng.f() * 3)
        for _ in 0..<chips {
            let x = pad + rng.f() * b.width, y = pad + rng.f() * b.height
            let rr = (0.35 + rng.f() * rng.f() * (worn ? 1.6 : 1.0)) * d
            en.setFillColor(gray: 0, alpha: (150 + rng.f() * 105) / 255)
            for k in 0..<7 {
                let a = CGFloat(k) / 7 * 2 * .pi, rad = rr * (0.6 + 0.6 * rng.f())
                let p = CGPoint(x: x + rad * cos(a), y: CGFloat(h) - (y + rad * sin(a)))
                if k == 0 { en.move(to: p) } else { en.addLine(to: p) }
            }
            en.closePath(); en.fillPath()
        }
        // the enamel's faint gloss, brighter toward the top
        en.setBlendMode(.sourceAtop)
        let gl = CGGradient(colorsSpace: cs, colors: [CGColor(red: 1, green: 1, blue: 1, alpha: 60 / 255), CGColor(red: 1, green: 1, blue: 1, alpha: 0)] as CFArray, locations: [0, 1])!
        en.saveGState(); en.clip(to: CGRect(x: 0, y: CGFloat(h) * 0.45, width: CGFloat(w), height: CGFloat(h) * 0.55))
        en.drawLinearGradient(gl, start: CGPoint(x: 0, y: CGFloat(h)), end: CGPoint(x: 0, y: 0), options: [])
        en.restoreGState()
        if let e = en.makeImage() { out.draw(e, in: CGRect(x: 0, y: 0, width: w, height: h)) }
        return out.makeImage()
    }
}

/// A ring's own history, in its own coordinates (marks along it, height across it) so it turns with
/// the ring (Android 0.1.14 Wear): fine scratches, dust, and places along its rims where the black
/// paint has worn through to the brass beneath.
struct RingWear {
    var scratches: [[CGFloat]] = [], dust: [[CGFloat]] = [], brass: [[CGFloat]] = []
    nonisolated(unsafe) private static var made: [String: RingWear] = [:]

    static func of(marks: Int, caption: String) -> RingWear {
        let key = "\(marks)|\(caption)"
        if let w = made[key] { return w }
        var s = UInt64(truncatingIfNeeded: caption.hashValue &* 31 &+ marks) | 1
        func f() -> CGFloat { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return CGFloat(s >> 40) / CGFloat(1 << 24) }
        let span = CGFloat(marks) + 2
        var w = RingWear()
        for _ in 0..<(Int(CGFloat(marks) * 1.4) + 3) { w.scratches.append([f() * span - 1, 0.15 + 0.7 * f(), 0.15 + 0.9 * f() * f(), (f() - 0.5) * 0.5, 0.05 + 0.10 * f()]) }
        for _ in 0..<(marks * 3 + 4) { w.dust.append([f() * span - 1, 0.1 + 0.8 * f(), 0.4 + 1.1 * f() * f(), f()]) }
        for _ in 0..<(marks / 2 + 1) { w.brass.append([f() * span - 1, f() < 0.5 ? 0 : 1, 0.10 + 0.40 * f() * f(), 0.18 + 0.30 * f()]) }
        made[key] = w
        return w
    }

    /// Drawn with the labels' cylinder projection: `p` the ring's position, `step` px a mark, `r` its radius.
    func draw(_ ctx: inout GraphicsContext, size: CGSize, p: CGFloat, step: CGFloat, r: CGFloat, cx: CGFloat) {
        func xAt(_ m: CGFloat) -> CGFloat? { let t = (m - p) * step / r; return abs(t) > 1.45 ? nil : cx + r * sin(t) }
        func fadeAt(_ m: CGFloat) -> CGFloat { min(max(cos((m - p) * step / r), 0), 1) }
        let brassC = Color(hex: 0xB8914E)
        // brass showing through at the ring's edges: short, soft-ended wear along the rims
        for b in brass {
            guard let x0 = xAt(b[0]), let x1 = xAt(b[0] + b[2]) else { continue }
            let f = fadeAt(b[0]) * b[3]
            let y = b[1] == 0 ? size.height * 0.035 : size.height * 0.965
            var l = Path(); l.move(to: CGPoint(x: x0, y: y)); l.addLine(to: CGPoint(x: x1, y: y))
            ctx.stroke(l, with: .linearGradient(Gradient(colors: [.clear, brassC.opacity(f), brassC.opacity(f * 0.8), .clear]),
                                                startPoint: CGPoint(x: x0, y: y), endPoint: CGPoint(x: x1, y: y)), lineWidth: size.height * 0.022)
        }
        // fine scratches: hairlines catching the light
        for sc in scratches {
            guard let x0 = xAt(sc[0]), let x1 = xAt(sc[0] + sc[2]) else { continue }
            let y = size.height * sc[1]
            var l = Path(); l.move(to: CGPoint(x: x0, y: y)); l.addLine(to: CGPoint(x: x1, y: y + sc[3] * size.height * 0.3))
            ctx.stroke(l, with: .color(.white.opacity(sc[4] * fadeAt(sc[0]))), lineWidth: 0.8 / 3)
        }
        // dust: pale specks, a few darker
        for d in dust {
            guard let x = xAt(d[0]) else { continue }
            let dark = d[3] > 0.8, rad = d[2] / 3
            ctx.fill(Path(ellipseIn: CGRect(x: x - rad, y: size.height * d[1] - rad, width: 2 * rad, height: 2 * rad)),
                     with: .color((dark ? Color.black : Color(hex: 0xD8D0C4)).opacity((dark ? 0.35 : 0.22) * fadeAt(d[0]))))
        }
    }
}
