import SwiftUI

/// The light meter, after the classic SLR finders (Android 0.1.12 MeterCard): a frosted-glass
/// scale strip coming in from under the frame's left border (the part beyond is in the dark),
/// paper-coloured with dark figures, the slow speeds (1/30 and longer) and the end caps red; a
/// green index at the strip's inner edge for the set speed; and the needle swinging in from
/// outside the frame to the speed the meter wants, with mass (it overshoots a little and settles).
/// Seen through the eyepiece rather than on the screen, the whole meter is sharp in the middle of
/// the finder and softens toward its corners, with a little lateral colour (MeterSoft.metal).
struct MeterCard: View {
    let setPos: Float
    let meterPos: Float
    @State private var needle: Float = -1.5

    var body: some View {
        GeometryReader { geo in
            let sz = SIMD2<Float>(Float(geo.size.width), Float(geo.size.height))
            ZStack {
                Card(setPos: setPos, needle: needle)
                    .layerEffect(ShaderLibrary.meterSoft(.float2(sz.x, sz.y), .float(1.8), .float(0.7), .float(0)),
                                 maxSampleOffset: CGSize(width: 4, height: 4))
                // the set speed's index: a reflection, head-up style, on its own added layer (Android 0.1.13)
                Index(setPos: setPos)
                    .layerEffect(ShaderLibrary.meterSoft(.float2(sz.x, sz.y), .float(2.6), .float(0.5), .float(0.85)),
                                 maxSampleOffset: CGSize(width: 6, height: 6))
                    .blendMode(.plusLighter)
            }
        }
        .allowsHitTesting(false)
        .onAppear { needle = clampPos(meterPos) }
        .onChange(of: meterPos) { _, v in
            withAnimation(.interpolatingSpring(stiffness: 60, damping: 11)) { needle = clampPos(v) }
        }
    }
    private func clampPos(_ v: Float) -> Float { min(max(v, -1.5), Float(shutterSpeeds.count) + 0.5) }

    /// Frosted glass: fine light and dark specks, tiled.
    static let frost: Image = {
        let n = 128
        var rng = SeededRNG(seed: 17)
        var px = [UInt8](repeating: 0, count: n * n * 4)
        for i in 0..<(n * n) {
            let v = rng.f()
            let a = abs(v - 0.5) * 0.32
            let (r, g, b): (CGFloat, CGFloat, CGFloat) = v > 0.5 ? (255, 255, 255) : (0x5A, 0x52, 0x48)
            px[i * 4] = UInt8(r * a); px[i * 4 + 1] = UInt8(g * a); px[i * 4 + 2] = UInt8(b * a); px[i * 4 + 3] = UInt8(255 * a)
        }
        let img = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                          provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return Image(decorative: img, scale: 2)
    }()

    /// The strip's place in a finder of `size`, its cap height and its step per speed.
    static func geometry(_ size: CGSize) -> (strip: CGRect, cap: CGFloat, step: CGFloat, y: (Float) -> CGFloat) {
        let u: CGFloat = 8
        let stripH = size.height * 0.62
        let strip = CGRect(x: -1.2 * u, y: (size.height - stripH) / 2, width: 5 * u, height: stripH)
        let cap = 2.0 * u, n = shutterSpeeds.count
        let step = (strip.height - 2 * cap) / CGFloat(n)
        return (strip, cap, step, { i in strip.minY + cap + (CGFloat(n - 1) - CGFloat(i) + 0.5) * step })   // fast at the top
    }

    /// The set-speed index as a reflection in the glass: pure green (it keeps its hue over a bright
    /// scene), a bloom round it, a faint ghost from the glass's far side, a brighter core.
    private struct Index: View {
        let setPos: Float
        var body: some View {
            Canvas { ctx, size in
                let u: CGFloat = 8
                let g = MeterCard.geometry(size)
                let ty = g.y(setPos), x0 = g.strip.maxX + 0.15 * u
                func tri(_ dx: CGFloat = 0, _ dy: CGFloat = 0, _ k: CGFloat = 1) -> Path {
                    let len = 1.15 * u * k, half = 0.40 * g.step * k, cx = x0 + 1.15 * u * (1 - k) * 0.35
                    var p = Path()
                    p.move(to: CGPoint(x: cx + dx, y: ty - half + dy)); p.addLine(to: CGPoint(x: cx + len + dx, y: ty + dy))
                    p.addLine(to: CGPoint(x: cx + dx, y: ty + half + dy)); p.closeSubpath()
                    return p
                }
                // bloom: a blurred copy, grown a little
                var bloom = ctx
                bloom.addFilter(.blur(radius: 0.9 * u))
                let bc = Color(red: 8 / 255, green: 0xD0 / 255.0, blue: 0x40 / 255.0, opacity: 120 / 255.0)
                bloom.fill(tri(), with: .color(bc))
                bloom.stroke(tri(), with: .color(bc), lineWidth: 0.3 * u)
                // the ghost, as from the glass's far side
                ctx.fill(tri(0.35 * u, -0.22 * u), with: .color(Color(hex: 0x14E05A).opacity(0.16)))
                // the index itself, and its brighter core
                ctx.fill(tri(), with: .color(Color(hex: 0x14E05A).opacity(0.78)))
                ctx.fill(tri(0, 0, 0.6), with: .color(Color(hex: 0x60FF90).opacity(0.30)))
            }
        }
    }

    private struct Card: View, Animatable {
        var setPos: Float
        var needle: Float
        var animatableData: Float { get { needle } set { needle = newValue } }
        private let ink = Color(hex: 0x2E2A26), red = Color(hex: 0xD83A22), paper = Color(hex: 0xEFE6D4)

        var body: some View {
            Canvas { ctx, size in
                let u: CGFloat = 8
                let stripH = size.height * 0.62
                let strip = CGRect(x: -1.2 * u, y: (size.height - stripH) / 2, width: 5 * u, height: stripH)
                let cap = 2.0 * u, n = shutterSpeeds.count
                let step = (strip.height - 2 * cap) / CGFloat(n)
                func y(_ i: Float) -> CGFloat { strip.minY + cap + (CGFloat(n - 1) - CGFloat(i) + 0.5) * step }   // fast at the top
                let corner = 0.35 * u
                // the strip: frosted glass, the finder's light coming through it, its caps red
                let body = Path(roundedRect: strip, cornerRadius: corner)
                ctx.fill(body, with: .linearGradient(Gradient(colors: [paper.opacity(0.62), paper.opacity(0.50)]),
                                                     startPoint: CGPoint(x: 0, y: strip.minY), endPoint: CGPoint(x: 0, y: strip.maxY)))
                ctx.fill(body, with: .tiledImage(MeterCard.frost))
                ctx.fill(Path(roundedRect: CGRect(x: strip.minX, y: strip.minY, width: strip.width, height: cap * 0.8), cornerRadius: corner), with: .color(red))
                ctx.fill(Path(roundedRect: CGRect(x: strip.minX, y: strip.maxY - cap * 0.8, width: strip.width, height: cap * 0.8), cornerRadius: corner), with: .color(red))
                ctx.fill(Path(CGRect(x: strip.minX, y: strip.minY + cap * 0.4, width: strip.width, height: cap * 0.4)), with: .color(red))
                ctx.fill(Path(CGRect(x: strip.minX, y: strip.maxY - cap * 0.8, width: strip.width, height: cap * 0.4)), with: .color(red))
                ctx.draw(Text("M").font(.custom("Jost", size: 1.0 * u).weight(.semibold)).foregroundColor(paper),
                         at: CGPoint(x: strip.maxX - 0.5 * u, y: strip.maxY - cap * 0.4), anchor: .trailing)
                // the figures, right-aligned, dark (red for 1/30 and slower); no ticks
                let fontPx = min(step * 0.62, strip.width * 0.24)
                for (i, sp) in shutterSpeeds.enumerated() {
                    ctx.draw(Text(sp.label).font(.custom("Jost", size: fontPx).weight(.medium)).foregroundColor(sp.seconds >= 1.0 / 30 ? red : ink),
                             at: CGPoint(x: strip.maxX - 0.45 * u, y: y(Float(i))), anchor: .trailing)
                }
                // the needle: in from the dark beyond the frame, aimed through the reading
                let pivot = CGPoint(x: strip.minX - 9 * u, y: strip.midY)
                let aim = CGPoint(x: 1.0 * u, y: y(needle))
                let reach = (1.15 * u - pivot.x) / (aim.x - pivot.x)
                var nl = Path(); nl.move(to: pivot)
                nl.addLine(to: CGPoint(x: pivot.x + (aim.x - pivot.x) * reach, y: pivot.y + (aim.y - pivot.y) * reach))
                ctx.stroke(nl, with: .color(Color(hex: 0xC81810)), style: StrokeStyle(lineWidth: max(1.6, 0.22 * u), lineCap: .round))
                // the frame's border beyond: the strip vanishes under it, softly
                ctx.fill(Path(CGRect(x: 0, y: strip.minY, width: 1.1 * u, height: strip.height)),
                         with: .linearGradient(Gradient(colors: [.black.opacity(0.55), .clear]), startPoint: .zero, endPoint: CGPoint(x: 1.1 * u, y: 0)))
            }
        }
    }
}
