import SwiftUI
import simd

/// A square button on the deck (BAG).
struct DeckButton: View {
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(.custom("Jost", size: 12).weight(.bold)).kerning(2).foregroundColor(Palette.amber)
                .frame(width: 64, height: 64)
                .background(RoundedRectangle(cornerRadius: 6).fill(Palette.panel))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.panelHi, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

/// The depth-of-field preview lever (Android DofLever): held, the finder shows the lens's blur
/// at the set aperture from the live depth; let go, the clean live view, as an SLR's finder is
/// wide open until its preview lever stops the lens down.
struct DofLever: View {
    let held: Bool
    let onHeld: (Bool) -> Void
    var body: some View {
        VStack(spacing: 8) {
            Circle()
                .fill(RadialGradient(colors: held ? [Palette.chromeLo, Color(hex: 0x2A2A28)] : [Palette.chromeHi, Palette.chromeLo],
                                     center: .center, startRadius: 0, endRadius: 15))
                .overlay(Circle().stroke(Palette.panelHi, lineWidth: 1))
                .frame(width: 30, height: 30)
                .scaleEffect(held ? 0.92 : 1)
            Text("DOF").font(.custom("Jost", size: 8).weight(.semibold)).kerning(1).foregroundColor(held ? Palette.cream : Palette.dim)
        }
        .padding(6)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in if !held { onHeld(true) } }.onEnded { _ in onHeld(false) })
    }
}

/// A chrome shutter release with a soft collar: it sinks as it is pressed.
struct ShutterRelease: View {
    let busy: Bool
    let release: () -> Void
    var body: some View {
        Button(action: release) { EmptyView() }
            .buttonStyle(Press(busy: busy))
            .frame(width: 92, height: 92)
    }

    private struct Press: ButtonStyle {
        let busy: Bool
        func makeBody(configuration: Configuration) -> some View {
            ZStack {
                Circle().fill(RadialGradient(colors: [Color(hex: 0x1A1918), Color(hex: 0x080808)], center: .center, startRadius: 0, endRadius: 46))
                Circle().fill(LinearGradient(colors: [Palette.chromeHi, Palette.chromeLo, Palette.chromeHi], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(Circle().stroke(busy ? Palette.led : Color(hex: 0x555552), lineWidth: 2))
                    .frame(width: 64, height: 64)
                    .scaleEffect(configuration.isPressed ? 0.9 : 1)
                    .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
            }
        }
    }
}

/// The finder's marks: bright-line corners and a microprism spot at the focus point.
struct FinderOverlay: View {
    let fx: CGFloat, fy: CGFloat
    var body: some View {
        Canvas { ctx, size in
            let c = Color(hex: 0xEDE3D0, alpha: 0.8)
            let l = min(size.width, size.height) * 0.06, m = min(size.width, size.height) * 0.04
            for (x, y, dx, dy) in [(m, m, 1.0, 1.0), (size.width - m, m, -1, 1), (m, size.height - m, 1, -1), (size.width - m, size.height - m, -1, -1)] {
                var p = Path(); p.move(to: CGPoint(x: x + dx * l, y: y)); p.addLine(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x, y: y + dy * l))
                ctx.stroke(p, with: .color(c), lineWidth: 2)
            }
            let ctr = CGPoint(x: fx * size.width, y: fy * size.height)
            let r = min(size.width, size.height) * 0.07
            ctx.stroke(Path(ellipseIn: CGRect(x: ctr.x - r, y: ctr.y - r, width: 2 * r, height: 2 * r)), with: .color(Color(hex: 0xEDE3D0, alpha: 0.6)), lineWidth: 1.5)
            let r2 = r * 0.55
            ctx.stroke(Path(ellipseIn: CGRect(x: ctr.x - r2, y: ctr.y - r2, width: 2 * r2, height: 2 * r2)), with: .color(Color(hex: 0xEDE3D0, alpha: 0.33)), lineWidth: 1)
            for k in 0..<12 {
                let a = CGFloat(k) * .pi / 6
                var p = Path()
                p.move(to: CGPoint(x: ctr.x + cos(a) * r * 0.6, y: ctr.y + sin(a) * r * 0.6))
                p.addLine(to: CGPoint(x: ctr.x + cos(a) * r * 0.95, y: ctr.y + sin(a) * r * 0.95))
                ctx.stroke(p, with: .color(Color(hex: 0xEDE3D0, alpha: 0.2)), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The wireframe colours of the parallax guide: warm cream light, and paler.
let wireWarm = Color(red: 1.0, green: 0.80, blue: 0.55, opacity: 0.80)
let wireCream = Color(red: 1.0, green: 0.92, blue: 0.80, opacity: 0.55)

/// A line as Vintage Click's wireframes draw it: a faint wide glow, a softer middle, a fine core.
func wire(_ ctx: inout GraphicsContext, _ a: CGPoint, _ b: CGPoint, _ colour: Color, _ alpha: Double = 1) {
    var p = Path(); p.move(to: a); p.addLine(to: b)
    for (w, k) in [(8.0, 0.16), (3.0, 0.35), (1.2, 1.0)] {
        ctx.stroke(p, with: .color(colour.opacity(alpha * k)), style: StrokeStyle(lineWidth: w, lineCap: .round))
    }
}

/// A tilt lens's sharp band: where the tilted plane of focus crosses a scene at the subject's
/// distance, through the focus point, as wide as the depth of field (Android SharpBand).
struct SharpBand: View {
    @ObservedObject var model: BodyModel
    var body: some View {
        let lens = model.lens
        let tilt = Movements.tiltDioptres(lens, SIMD2(model.tiltX, model.tiltY))
        let g = CGFloat(simd_length(tilt))
        Canvas { ctx, size in
            if g < 1e-4 { return }
            ctx.blendMode = .plusLighter
            let hd = hypot(size.width / 2, size.height / 2)
            let f = CGFloat(lens.focalMM) / 1000
            let s = CGFloat(model.focusM.flatMap { $0.isFinite ? $0 : nil } ?? 2)
            let dofD = 0.00003 / ((f / CGFloat(model.fNumber)) * f / (1 - f / s))
            let half = min(max(dofD / g * hd, 4), max(size.width, size.height))
            let dir = CGPoint(x: CGFloat(tilt.x) / g, y: CGFloat(tilt.y) / g), along = CGPoint(x: -dir.y, y: dir.x)
            let c = CGPoint(x: CGFloat(model.focusX) * size.width, y: CGFloat(model.focusY) * size.height)
            let L = max(size.width, size.height) * 1.5
            func pt(_ k: CGFloat, _ t: CGFloat) -> CGPoint { CGPoint(x: c.x + dir.x * k + along.x * t, y: c.y + dir.y * k + along.y * t) }
            wire(&ctx, pt(half, -L), pt(half, L), wireWarm)
            wire(&ctx, pt(-half, -L), pt(-half, L), wireWarm)
            wire(&ctx, pt(0, -L), pt(0, L), wireCream, 0.3)
        }
        .allowsHitTesting(false)
    }
}

/// A shift lens's guides: verticals and horizontals to straighten buildings against.
struct ShiftGuides: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.blendMode = .plusLighter
            for k in 1...5 { let x = size.width * CGFloat(k) / 6; wire(&ctx, CGPoint(x: x, y: 0), CGPoint(x: x, y: size.height), wireCream, 0.32 / 0.55) }
            for k in 1...3 { let y = size.height * CGFloat(k) / 4; wire(&ctx, CGPoint(x: 0, y: y), CGPoint(x: size.width, y: y), wireCream, 0.32 / 0.55) }
        }
        .allowsHitTesting(false)
    }
}

/// The mirror's edge crossing the focusing screen: dark from the bottom up to `m` of the way, with
/// a soft leading edge (it moves faster than the eye can follow).
struct MirrorShade: View {
    let m: CGFloat
    var body: some View {
        Canvas { ctx, size in
            let edge = size.height * (1 - m), feather = size.height * 0.10
            ctx.fill(Path(CGRect(x: 0, y: edge, width: size.width, height: size.height - edge)), with: .color(.black))
            ctx.fill(Path(CGRect(x: 0, y: edge - feather, width: size.width, height: feather)),
                     with: .linearGradient(Gradient(colors: [.clear, .black]), startPoint: CGPoint(x: 0, y: edge - feather), endPoint: CGPoint(x: 0, y: edge)))
        }
        .allowsHitTesting(false)
    }
}

/// The focusing screen itself (Android 0.1.12 GroundGlass): a fine fixed matte grain (the ground
/// surface), the brighter centre and dimmer edges a screen has, and the faint rings of its Fresnel.
struct GroundGlass: View {
    @Environment(\.displayScale) private var displayScale
    static let grain: CGImage = {
        let n = 256
        var rng = SeededRNG(seed: 41)
        var px = [UInt8](repeating: 0, count: n * n * 4)
        for i in 0..<(n * n) {
            let v = rng.f()
            // most of the surface a hair light or dark, now and then a brighter grain catching the light
            let a = v > 0.985 ? 0.16 : abs(v - 0.5) * 0.11
            let c: CGFloat = v > 0.5 ? 255 : 0
            px[i * 4] = UInt8(c * a); px[i * 4 + 1] = UInt8(c * a); px[i * 4 + 2] = UInt8(c * a); px[i * 4 + 3] = UInt8(255 * a)
        }
        return CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }()
    var body: some View {
        Canvas { ctx, size in
            // the grain, tiled at the screen's own fine scale (a pixel a grain)
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .tiledImage(Image(decorative: Self.grain, scale: displayScale)))
            // brighter in the middle, falling off to the corners (the screen's hot spot)
            let r = max(size.width, size.height) * 0.75, c = CGPoint(x: size.width / 2, y: size.height / 2)
            ctx.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .radialGradient(Gradient(colors: [.white.opacity(0.05), .clear, .black.opacity(0.22)]), center: c, startRadius: 0, endRadius: r))
            // the Fresnel's rings, barely there
            var rad: CGFloat = 5.5
            var rings = Path()
            while rad < r { rings.addEllipse(in: CGRect(x: c.x - rad, y: c.y - rad, width: 2 * rad, height: 2 * rad)); rad += 5.5 }
            ctx.stroke(rings, with: .color(.white.opacity(0.018)), lineWidth: 0.6)
        }
        .allowsHitTesting(false)
    }
}
