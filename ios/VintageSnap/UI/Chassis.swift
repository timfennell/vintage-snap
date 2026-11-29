import Combine
import SwiftUI
#if !targetEnvironment(macCatalyst)
import CoreMotion
#endif

/// The camera body's shared studio (Android 0.1.15 Chassis + BrassLight): every metal surface
/// (Chassis.metal) reflects one outdoor world, tinted by the scene the finder sees (sky, horizon,
/// ground: sampled from the live picture, eased) and turned by the phone's tilt: the key light's
/// direction on the screen, and which way is up (the sky stays up in landscape; kept when flat).
@MainActor
final class ChassisEnv: ObservableObject {
    static let shared = ChassisEnv()

    @Published private(set) var light = SIMD2<Float>(-0.35, -0.42)
    @Published private(set) var up = SIMD2<Float>(0, -1)
    @Published private(set) var sky = SIMD3<Float>(0.62, 0.66, 0.72)
    @Published private(set) var horizon = SIMD3<Float>(0.40, 0.38, 0.34)
    @Published private(set) var ground = SIMD3<Float>(0.30, 0.25, 0.20)

    #if !targetEnvironment(macCatalyst)
    private let motion = CMMotionManager()
    #endif
    private var sampler: Timer?
    private var darkRun = 0
    /// Through a capture the preview goes black: the reflected world keeps its scene (Android 0.1.21).
    private var blindUntil = Date.distantPast
    func holdThroughCapture() { blindUntil = Date().addingTimeInterval(5) }
    private var target: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)?
    private var easer: Timer?

    private func ease() {
        guard let t = target else { return }
        func step(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { a + (b - a) * 0.08 }
        func far(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool { abs(a.x - b.x) + abs(a.y - b.y) + abs(a.z - b.z) > 0.002 }
        guard far(sky, t.0) || far(horizon, t.1) || far(ground, t.2) else { return }
        sky = step(sky, t.0); horizon = step(horizon, t.1); ground = step(ground, t.2)
    }

    /// Starts following the phone's tilt and the finder's picture.
    func start(frames: LiveFrames?) {
        #if !targetEnvironment(macCatalyst)
        if motion.isDeviceMotionAvailable && !motion.isDeviceMotionActive {
            motion.deviceMotionUpdateInterval = 1.0 / 60
            var sx: Float = -0.35, sy: Float = -0.42, ux: Float = 0, uy: Float = -1
            motion.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
                guard let self, let g = m?.gravity else { return }
                // Android's gravity sensor reads the other way round (+y when upright)
                let gx = Float(-g.x), gy = Float(-g.y)
                let tx = min(max(-0.25 + gx * 0.55, -0.75), 0.75), ty = min(max(-0.55 * min(max(gy, -1), 1) - 0.05, -0.75), 0.75)
                sx += (tx - sx) * 0.12; sy += (ty - sy) * 0.12
                if abs(self.light.x - sx) + abs(self.light.y - sy) > 0.004 { self.light = SIMD2(sx, sy) }
                // which way is up on the screen (kept when the phone lies flat)
                let vx = gx, vy = -gy, vl = hypot(vx, vy)
                if vl > 0.3 {
                    ux += (vx / vl - ux) * 0.15; uy += (vy / vl - uy) * 0.15
                    let n = max(hypot(ux, uy), 1e-3), nu = SIMD2(ux / n, uy / n)
                    if abs(nu.x - self.up.x) + abs(nu.y - self.up.y) > 0.004 { self.up = nu }
                }
            }
        }
        #endif
        sampler?.invalidate()
        guard let frames else { return }
        sampler = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let pic = frames.picture(minWidth: 24) else { return }
            Task { @MainActor in self?.sample(pic) }
        }
        if let pic = frames.picture(minWidth: 24) { sample(pic) }
    }

    /// The finder's picture in three bands (top: sky, middle: horizon, bottom: ground), eased; only
    /// a clear change is published (each one redraws the metal).
    private func sample(_ p: Picture8) {
        func band(_ y0: Int, _ y1: Int) -> SIMD3<Float> {
            var s = SIMD3<Float>(0, 0, 0), n: Float = 0
            for y in stride(from: y0, to: y1, by: 2) { for x in stride(from: 0, to: p.width, by: 2) {
                let i = (y * p.width + x) * 4
                s += SIMD3(Float(p.rgba[i]), Float(p.rgba[i + 1]), Float(p.rgba[i + 2])) / 255; n += 1
            } }
            return n > 0 ? s / n : SIMD3(0.5, 0.5, 0.5)
        }
        let h = p.height
        let s0 = band(0, h * 3 / 8), m0 = band(h * 3 / 8, h * 5 / 8), g0 = band(h * 5 / 8, h)
        // a flash guard (Android 0.1.16): a black or much darker frame (the camera handing back an
        // empty one) is taken only if it lasts six samples
        func lum(_ c: SIMD3<Float>) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
        let now = (lum(s0) + lum(m0) + lum(g0)) / 3, was = (lum(sky) + lum(horizon) + lum(ground)) / 3
        // through a capture (Android 5540d74): the camera comes back dim, not black, while its exposure
        // settles; until the scene is back to three quarters of its light (or 5 s pass), hold
        if Date() < blindUntil {
            if now < 0.75 * was { return }
            blindUntil = .distantPast
        }
        if now < 0.04 || now < 0.4 * was { darkRun += 1; if darkRun < 6 { return } } else { darkRun = 0 }
        // the sampled tones are a target the shown ones ease toward (Android 0.1.18: no stepping)
        target = (s0, m0, g0)
        if easer == nil {
            easer = Timer.scheduledTimer(withTimeInterval: 1.0 / 25, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.ease() }
            }
        }
    }

    /// A surface shader from Chassis.metal: its own arguments, then the shared studio's.
    func shader(_ name: String, _ size: CGSize, _ args: [Shader.Argument] = [], light: SIMD2<Float>? = nil, up: SIMD2<Float>? = nil) -> Shader {
        let l = light ?? self.light, u = up ?? self.up
        return Shader(function: ShaderFunction(library: .default, name: name),
                      arguments: [.float2(Float(size.width), Float(size.height))] + args + [
                        .float4(l.x, l.y, u.x, u.y),
                        .float3(sky.x, sky.y, sky.z), .float3(horizon.x, horizon.y, horizon.z), .float3(ground.x, ground.y, ground.z)])
    }
}

/// The shadow under a round control on the deck (Android 0.1.18): a contact shadow tight under its
/// edge and a wide soft one cast away from the light, both falling off smoothly.
struct DeckShadow: View {
    @ObservedObject var env = ChassisEnv.shared
    var scale: CGFloat = 1
    var body: some View {
        Canvas { ctx, size in
            let l = env.light, r = min(size.width, size.height) / 2 * scale
            let near = CGPoint(x: size.width / 2 - CGFloat(l.x), y: size.height / 2 - CGFloat(l.y) + 1)
            ctx.fill(Path(ellipseIn: CGRect(x: near.x - r * 1.08, y: near.y - r * 1.08, width: r * 2.16, height: r * 2.16)),
                     with: .radialGradient(Gradient(stops: [.init(color: .black.opacity(0.22), location: 0.80 / 1.08), .init(color: .black.opacity(0.10), location: 0.92 / 1.08),
                                                            .init(color: .clear, location: 1)]), center: near, startRadius: 0, endRadius: r * 1.08))
            let far = CGPoint(x: size.width / 2 - CGFloat(l.x) * 4, y: size.height / 2 - CGFloat(l.y) * 4 + 3)
            ctx.fill(Path(ellipseIn: CGRect(x: far.x - r * 1.55, y: far.y - r * 1.55, width: r * 3.1, height: r * 3.1)),
                     with: .radialGradient(Gradient(stops: [.init(color: .black.opacity(0.10), location: 0), .init(color: .black.opacity(0.07), location: 0.6),
                                                            .init(color: .black.opacity(0.03), location: 0.85), .init(color: .clear, location: 1)]),
                                           center: far, startRadius: 0, endRadius: r * 1.55))
        }
        .allowsHitTesting(false)
    }
}

/// A label on the deck, engraved into the steel and filled black: all one size and baseline.
struct DeckLabel: View {
    let text: String
    @Environment(\.displayScale) private var displayScale
    var body: some View {
        Canvas { ctx, size in
            // one scale for every label (fitting each to a height would size the letters differently)
            guard let img = Engraving.image(text, colour: Color(hex: 0x121212).resolve(in: EnvironmentValues()), scale: displayScale * 0.58, seed: text.count * 977) else { return }
            let w = CGFloat(img.width) / displayScale, h = CGFloat(img.height) / displayScale
            ctx.draw(Image(decorative: img, scale: displayScale), in: CGRect(x: size.width / 2 - w / 2, y: size.height / 2 - h / 2, width: w, height: h))
        }
        .frame(width: 60, height: 16)
        .allowsHitTesting(false)
    }
}
