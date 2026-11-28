import SwiftUI

/// One ring of a lens barrel, seen from above the camera (Android ui/Rings.kt): a cylinder
/// whose engraved scale turns under a fixed index mark. Drag sideways to turn it.
/// `position` is in scale marks (0 = the first label); `detents` snap to marks when the
/// finger lifts (an aperture ring's clicks), else it rests where left (a focus ring).
/// `onDetent` fires as each mark passes the index. `extraMarks` are small coloured ticks
/// at fractional positions (the DoF scale).
struct BarrelRing: View {
    let labels: [String]
    @Binding var position: Float
    var detents: Bool
    var onDetent: () -> Void = {}
    var onTap: (() -> Void)? = nil
    var caption = ""
    var extraMarks: [(Float, Color)] = []
    var labelColor: (Int) -> Color = { _ in Palette.engraving }
    var height: CGFloat = 64
    var spacing: CGFloat = 64
    var knurled = true
    /// The finder's warm light from above on the ring (0...1: the scene's brightness, quantised).
    var finderLight: CGFloat = 0
    /// The lens maker's ring (Android 0.1.18).
    var style = RingStyle.of("")
    @Environment(\.displayScale) private var displayScale
    @ObservedObject private var env = ChassisEnv.shared

    @State private var dragStart: Float?
    @State private var settle: DispatchWorkItem?

    var body: some View {
        let maxPos = Float(max(labels.count - 1, 0))
        Canvas { ctx, size in
            let p = CGFloat(position.isNaN ? 0 : position)
            let r = size.width * 0.62                  // the cylinder's radius
            let cx = size.width / 2
            // the ring's own wear, turning with it: scratches, dust, black paint rubbed through to brass
            RingWear.of(marks: labels.count, caption: caption).draw(&ctx, size: size, p: p, step: spacing, r: r, cx: cx)
            let env = EnvironmentValues()
            for (i, label) in labels.enumerated() {
                let theta = (CGFloat(i) - p) * spacing / r
                if abs(theta) > 1.45 { continue }
                let x = cx + r * sin(theta)
                let fade = min(max(cos(theta), 0), 1)
                // engraved and enamel-filled, foreshortened toward the cylinder's sides
                // the maker's ink; the accents (infinity, the slow speeds, the widest stop) in the maker's colour
                let lc: Color = { let c = labelColor(i); return c == Palette.engraving ? style.ink : (c == Palette.orange || c == Palette.amber ? style.accent : c) }()
                if let img = Engraving.image(label, colour: lc.resolve(in: env), scale: displayScale, seed: i * 7919 + label.count * 131,
                                             typeface: style.typeface, engraved: style.engraved) {
                    let sx = (0.75 + 0.25 * fade) * (0.35 + 0.65 * fade), sy = 0.75 + 0.25 * fade
                    let w = CGFloat(img.width) / displayScale * sx, h = CGFloat(img.height) / displayScale * sy
                    var g = ctx; g.opacity = fade
                    g.draw(Image(decorative: img, scale: displayScale), in: CGRect(x: x - w / 2, y: size.height * 0.52 - h / 2, width: w, height: h))
                }
                if i < labels.count - 1 {             // a minor tick between marks
                    let tx = cx + r * sin(theta + 0.5 * spacing / r)
                    var path = Path(); path.move(to: CGPoint(x: tx, y: size.height * 0.78)); path.addLine(to: CGPoint(x: tx, y: size.height * 0.88))
                    ctx.stroke(path, with: .color(Palette.engraving.opacity(0.35 * fade)), lineWidth: 1.5)
                }
            }
            // the finder's glow from above on the ring's upper surface: strongest under its middle, warm
            if finderLight > 0.01 {
                ctx.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: size.height * 0.62)),
                         with: .radialGradient(Gradient(colors: [Color(hex: 0xFFE4BE).opacity(0.16 * finderLight), Color(hex: 0xFFD9A8).opacity(0.05 * finderLight), .clear]),
                                               center: CGPoint(x: cx, y: -size.height * 0.25), startRadius: 0, endRadius: size.width * 0.55))
                ctx.fill(Path(CGRect(x: size.width * 0.18, y: size.height * 0.02, width: size.width * 0.64, height: 1.2 / 3)),
                         with: .color(Color(hex: 0xFFE8C8).opacity(0.10 * finderLight)))
            }
            for (at, colour) in extraMarks {
                let theta = (CGFloat(at) - p) * spacing / r
                if abs(theta) > 1.45 { continue }
                let x = cx + r * sin(theta)
                var path = Path(); path.move(to: CGPoint(x: x, y: size.height * 0.12)); path.addLine(to: CGPoint(x: x, y: size.height * 0.3))
                ctx.stroke(path, with: .color(colour), lineWidth: 3)
            }
            // the index: a fixed triangle on the barrel above the ring
            var tri = Path()
            tri.move(to: CGPoint(x: cx - 7, y: 0)); tri.addLine(to: CGPoint(x: cx + 7, y: 0)); tri.addLine(to: CGPoint(x: cx, y: 12)); tri.closeSubpath()
            ctx.fill(tri, with: .color(Palette.orange))
            if !caption.isEmpty {
                ctx.draw(Text(caption).font(.custom("Jost", size: 10.5).weight(.bold)).kerning(1.8).foregroundColor(Palette.amber),
                         at: CGPoint(x: 10, y: 4), anchor: .topLeading)
            }
        }
        // the barrel itself: glossy black enamel over brass on the GPU (Chassis.metal), turning with the ring
        .background(GeometryReader { g in
            let p = Float(position.isNaN ? 0 : position)
            Rectangle().fill(env.shader("barrelRing", g.size, [.float(p * Float(spacing)), .float(Float(g.size.width * 0.62)),
                                                              .float(knurled ? 1 : 0), .float((Float(labels.count) * 1.7 + Float(caption.count)).truncatingRemainder(dividingBy: 6.28)),
                                                              .float(Float(style.finish)), .float3(style.under.x, style.under.y, style.under.z), .float(Float(style.knurl))]))
        })
        // its sides out of focus as they turn away (the caption strip stays sharp)
        .compositingGroup()
        .visualEffect { content, proxy in
            content.layerEffect(ShaderLibrary.sideBlur(.float2(Float(proxy.size.width), Float(proxy.size.height)), .float(2.2)), maxSampleOffset: CGSize(width: 4, height: 2))
        }
        .frame(height: height)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2)
            .onChanged { g in
                let start = dragStart ?? (position.isNaN ? 0 : position)
                if dragStart == nil { dragStart = start }
                let before = position.isNaN ? start : position
                let next = min(max(start - Float(g.translation.width / spacing), -0.35), maxPos + 0.35)
                if floor(next + 0.5) != floor(before + 0.5) { onDetent() }
                position = min(max(next, 0), maxPos)
                scheduleSnap()
            }
            .onEnded { _ in
                dragStart = nil
                snapNow()
            })
        .simultaneousGesture(TapGesture().onEnded { onTap?() })
    }

    /// A ring with clicks comes to rest on one: when the finger lifts, and in any case a moment
    /// after it stops moving (a drag's end doesn't always arrive, e.g. from a trackpad).
    private func scheduleSnap() {
        guard detents else { return }
        settle?.cancel()
        let w = DispatchWorkItem { dragStart = nil; snapNow() }
        settle = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }

    private func snapNow() {
        settle?.cancel(); settle = nil
        guard detents, !position.isNaN, position != position.rounded() else { return }
        withAnimation(.spring(response: 0.18, dampingFraction: 0.8)) { position = position.rounded() }
    }

    /// The cylinder: dark at its edges, a soft highlight along it, knurled grip bands.
    private func drawBarrel(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let g = Gradient(stops: [.init(color: Color(hex: 0x050505), location: 0), .init(color: Color(hex: 0x161514), location: 0.18),
                                 .init(color: Color(hex: 0x201F1D), location: 0.42), .init(color: Color(hex: 0x121110), location: 0.6),
                                 .init(color: Color(hex: 0x040403), location: 1)])
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(g, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        if knurled {
            let band = size.height * 0.16
            var x: CGFloat = 0
            while x < size.width {
                var a = Path(); a.move(to: CGPoint(x: x, y: size.height - band)); a.addLine(to: CGPoint(x: x + 3, y: size.height))
                ctx.stroke(a, with: .color(.white.opacity(0.12)), lineWidth: 1.2)
                var b = Path(); b.move(to: CGPoint(x: x + 2, y: size.height - band)); b.addLine(to: CGPoint(x: x + 5, y: size.height))
                ctx.stroke(b, with: .color(.black.opacity(0.33)), lineWidth: 1.2)
                x += 7
            }
        }
        ctx.fill(Path(CGRect(x: 0, y: size.height * 0.36, width: size.width, height: 1.5)), with: .color(.white.opacity(0.13)))
    }
}
