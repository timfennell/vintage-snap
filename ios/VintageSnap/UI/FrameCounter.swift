import SwiftUI

/// The frame counter, as on an SLR's top plate (Android CameraScreen.FrameCounter): a black
/// dial with the frames engraved round its rim (S, then even frames as numerals and odd ones
/// as dots, the roll's last frame in orange) turning one click per frame under a small domed
/// window in a chrome bezel, read against a red index above.
struct FrameCounter: View {
    let shot: Int
    let total: Int

    var body: some View {
        Dial(turn: Double(shot), total: total)
            .frame(width: 48, height: 48)
    }

    private struct Dial: View, Animatable {
        var turn: Double
        let total: Int
        var animatableData: Double { get { turn } set { turn = newValue } }

        var body: some View {
            Canvas { ctx, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let outer = min(size.width, size.height) / 2, win = outer * 0.72
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - outer, y: c.y - outer, width: 2 * outer, height: 2 * outer)),
                         with: .linearGradient(Gradient(colors: [Color(hex: 0xE8E8E4), Color(hex: 0x6E6E6A), Color(hex: 0xBDBDB8), Color(hex: 0x3A3A38)]),
                                               startPoint: CGPoint(x: c.x, y: 0), endPoint: CGPoint(x: c.x, y: size.height)))
                let inner = outer * 0.86
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - inner, y: c.y - inner, width: 2 * inner, height: 2 * inner)), with: .color(Color(hex: 0x151514)))
                let window = Path(ellipseIn: CGRect(x: c.x - win, y: c.y - win, width: 2 * win, height: 2 * win))
                var d = ctx
                d.clip(to: window)
                d.fill(window, with: .color(Color(hex: 0x0C0C0B)))
                let R = win * 2.6
                let hub = CGPoint(x: c.x, y: c.y + R - win * 0.15)
                for f in -2...(total + 2) {
                    let ang = (Double(f) - turn) * 15
                    if abs(ang) > 50 { continue }
                    var r = d
                    r.translateBy(x: hub.x, y: hub.y); r.rotate(by: .degrees(ang)); r.translateBy(x: -hub.x, y: -hub.y)
                    let top = CGPoint(x: hub.x, y: hub.y - R)
                    let col: Color = f < 0 ? Palette.led : (f == total ? Palette.orange : (f > total ? Color(hex: 0x6A6A66) : Palette.engraving))
                    if f == -2 || (f >= 0 && f % 2 == 0) {
                        r.draw(Text(f == -2 ? "S" : "\(f)").font(.custom("Jost", size: win * 0.62).weight(.semibold)).foregroundColor(col), at: top)
                    } else {
                        let rr = win * 0.07
                        r.fill(Path(ellipseIn: CGRect(x: top.x - rr, y: top.y - rr, width: 2 * rr, height: 2 * rr)), with: .color(col))
                    }
                    var tick = Path(); tick.move(to: CGPoint(x: top.x, y: top.y + win * 0.48)); tick.addLine(to: CGPoint(x: top.x, y: top.y + win * 0.62))
                    r.stroke(tick, with: .color(col.opacity(0.5)), lineWidth: win * 0.04)
                }
                d.fill(window, with: .radialGradient(Gradient(stops: [.init(color: .clear, location: 0.6), .init(color: .black.opacity(0.8), location: 1)]),
                                                     center: c, startRadius: 0, endRadius: win))
                var idx = Path()
                idx.move(to: CGPoint(x: c.x - win * 0.12, y: c.y - win * 0.98)); idx.addLine(to: CGPoint(x: c.x + win * 0.12, y: c.y - win * 0.98))
                idx.addLine(to: CGPoint(x: c.x, y: c.y - win * 0.78)); idx.closeSubpath()
                d.fill(idx, with: .color(Palette.led))
                // the glass: a domed highlight toward the light, a faint glint on the far side (Android 0.1.16)
                let l = ChassisEnv.shared.light
                let ln = max(hypot(CGFloat(l.x), CGFloat(l.y)), 0.2), gx = CGFloat(l.x) / ln, gy = CGFloat(l.y) / ln
                let hc = CGPoint(x: c.x + gx * win * 0.38, y: c.y + gy * win * 0.38)
                d.fill(Path(ellipseIn: CGRect(x: hc.x - win * 0.55, y: hc.y - win * 0.40, width: win * 1.10, height: win * 0.80)),
                       with: .radialGradient(Gradient(colors: [.white.opacity(0.25), .clear]), center: hc, startRadius: 0, endRadius: win * 0.55))
                let glintAt = atan2(-gy, -gx) * 180 / .pi
                var arc = Path()
                arc.addArc(center: c, radius: win * 0.82, startAngle: .degrees(glintAt - 50), endAngle: .degrees(glintAt + 50), clockwise: false)
                d.stroke(arc, with: .color(.white.opacity(0.2)), lineWidth: win * 0.05)
                ctx.stroke(window, with: .color(Color(hex: 0x050505)), lineWidth: outer * 0.06)
            }
        }
    }
}
