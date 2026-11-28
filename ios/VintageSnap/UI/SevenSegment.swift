import SwiftUI

/// A red LED readout as an old SLR's (Android ui/Finder.kt SevenSegment): a module of fixed
/// digit `cells` that never moves. The value sits right-aligned in its cells, unused cells stay
/// dark (their segments faintly there), a decimal point lights inside its digit's cell, a
/// `prefix` (F, T, S) has its own cells to the left, and a unit (`suffix`: m, °, ") has a slot
/// of its own on the right, kept even when dark.
struct SevenSegment: View {
    let value: String
    let cells: Int
    var prefix = ""
    var suffix: String? = nil
    var height: CGFloat = 20
    var color = Palette.led

    private static func segments(_ ch: Character) -> String? {
        switch ch {
        case "0": return "abcdef"; case "1": return "bc"; case "2": return "abdeg"; case "3": return "abcdg"; case "4": return "bcfg"
        case "5": return "acdfg"; case "6": return "acdefg"; case "7": return "abc"; case "8": return "abcdefg"; case "9": return "abcdfg"
        case "F": return "aefg"; case "-": return "g"; case "A": return "abcefg"; case "E": return "adefg"; case "L": return "def"
        case "P": return "abefg"; case "r": return "eg"; case "n": return "ceg"; case "o": return "cdeg"; case "H": return "bcefg"
        case "M": return "abcef"; case " ": return ""
        default: return nil
        }
    }

    var body: some View {
        var parsed: [(Character, Bool)] = []
        for c in value { if c == ".", !parsed.isEmpty { parsed[parsed.count - 1].1 = true } else if c != "." { parsed.append((c, false)) } }
        let shown = Array(repeating: (Character(" "), false), count: max(0, cells - parsed.count)) + parsed.suffix(cells)
        let all = prefix.map { ($0, false) } + shown
        let digitW = height * 0.55, cellW = digitW + height * 0.12, slotW = height * 0.5
        let total = cellW * CGFloat(all.count) + (suffix != nil ? slotW : 0)
        return Canvas { ctx, size in
            let h = size.height, th = h * 0.12
            for (i, cell) in all.enumerated() {
                let x = CGFloat(i) * cellW
                if let seg = Self.segments(cell.0) { drawDigit(&ctx, x, digitW, h, th, seg) }
                else {
                    drawDigit(&ctx, x, digitW, h, th, "")
                    glyph(&ctx, String(cell.0), x, digitW, h, cell.0 == "∞" ? 0.8 : 0.7, th)
                }
                let dot = CGPoint(x: x + digitW + h * 0.04, y: h * 0.92)
                let r = th * 0.7
                if cell.1 {
                    ctx.fill(Path(ellipseIn: CGRect(x: dot.x - r * 3.5, y: dot.y - r * 3.5, width: r * 7, height: r * 7)),
                             with: .radialGradient(Gradient(colors: [color.opacity(0.4), .clear]), center: dot, startRadius: 0, endRadius: r * 3.5))
                    ctx.fill(Path(ellipseIn: CGRect(x: dot.x - r, y: dot.y - r, width: 2 * r, height: 2 * r)), with: .color(color))
                } else {
                    ctx.fill(Path(ellipseIn: CGRect(x: dot.x - r, y: dot.y - r, width: 2 * r, height: 2 * r)), with: .color(color.opacity(0.07)))
                }
            }
            if let s = suffix, !s.isEmpty { glyph(&ctx, s, CGFloat(all.count) * cellW, slotW, h, 0.55, th) }
        }
        .frame(width: total, height: height)
    }

    private func glyph(_ ctx: inout GraphicsContext, _ ch: String, _ x: CGFloat, _ w: CGFloat, _ h: CGFloat, _ scale: CGFloat, _ th: CGFloat) {
        var c = ctx
        c.addFilter(.shadow(color: color.opacity(0.9), radius: th * 1.1))
        c.draw(Text(ch).font(.custom("Jost", size: h * scale).weight(.medium)).foregroundColor(color),
               at: CGPoint(x: x + w / 2, y: h), anchor: .bottom)
    }

    /// One slanted seven-segment digit at x, width w, height h, segment thickness th.
    private func drawDigit(_ ctx: inout GraphicsContext, _ x: CGFloat, _ w: CGFloat, _ h: CGFloat, _ th: CGFloat, _ lit: String) {
        let slant = 0.12 * h
        func pt(_ u: CGFloat, _ v: CGFloat) -> CGPoint { CGPoint(x: x + u * w + slant * (1 - v / h), y: v) }
        let m = h / 2, g = th * 0.35
        let segs: [(Character, [CGPoint])] = [
            ("a", [pt(0.12, 0), pt(0.88, 0), pt(0.76, th), pt(0.24, th)]),
            ("b", [pt(1, g), pt(1, m - g), pt(0.86, m - th / 2 - g), pt(0.86, th + g)]),
            ("c", [pt(1, m + g), pt(1, h - g), pt(0.86, h - th - g), pt(0.86, m + th / 2 + g)]),
            ("d", [pt(0.24, h - th), pt(0.76, h - th), pt(0.88, h), pt(0.12, h)]),
            ("e", [pt(0, m + g), pt(0.14, m + th / 2 + g), pt(0.14, h - th - g), pt(0, h - g)]),
            ("f", [pt(0, g), pt(0.14, th + g), pt(0.14, m - th / 2 - g), pt(0, m - g)]),
            ("g", [pt(0.12, m), pt(0.24, m - th / 2), pt(0.76, m - th / 2), pt(0.88, m), pt(0.76, m + th / 2), pt(0.24, m + th / 2)]),
        ]
        var litPath = Path()
        for (name, poly) in segs {
            var p = Path(); p.addLines(poly); p.closeSubpath()
            if lit.contains(name) { litPath.addPath(p) } else { ctx.fill(p, with: .color(color.opacity(0.07))) }
        }
        if lit.isEmpty { return }
        // the glow: a wide faint haze, a tight bright one, then the segments with a hotter core
        for (radius, alpha) in [(th * 2.2, 0.45), (th * 0.8, 0.7)] {
            var c = ctx; c.addFilter(.blur(radius: radius)); c.fill(litPath, with: .color(color.opacity(alpha)))
        }
        ctx.fill(litPath, with: .color(color))
        ctx.stroke(litPath, with: .color(Color(hex: 0xFFB08A).opacity(0.35)), lineWidth: th * 0.25)
    }
}
