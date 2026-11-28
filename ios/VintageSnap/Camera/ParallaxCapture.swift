#if !targetEnvironment(macCatalyst)
import ARKit
import CoreImage
import SwiftUI

/// Parallax capture (Android ParallaxCapture, Tim's design): right after the hero shot, ARKit
/// tracks the phone from where it was held. A ghost camera, drawn as Vintage Click draws its light
/// heads (warm cream wireframes of light), waits a few centimetres to the left with the frame it
/// should see; as the phone glides over, the frame closes on the finder's edges, and when position
/// and angle line up it all turns green and the frame is taken by itself. Then the right. Each
/// frame is saved with ARKit's pose and the camera's intrinsics (and LiDAR depth where the phone
/// has it): centre.jpg (where the hero was taken), left.jpg, right.jpg and parallax.json in `dir`,
/// in Android's layout (pose: the sensor's, x right, y up, looking down -z, column-major).
@MainActor
final class ParallaxCapture: NSObject, ObservableObject, ARSessionDelegate {
    enum Phase { case starting, left, right, done, failed }
    @Published private(set) var phase = Phase.starting
    @Published private(set) var hint = "finding the room…"
    /// 0 far from the target, 1 on it.
    @Published private(set) var closeness: Float = 0
    /// The wireframes, projected into the view (points): from, to, colour.
    @Published private(set) var lines: [(CGPoint, CGPoint, Color)] = []

    static var available: Bool { ARWorldTrackingConfiguration.isSupported }

    let session = ARSession()
    let dir: URL
    /// The view's size (set by the finder), for projecting the wires.
    var viewport = CGSize(width: 300, height: 450)
    private let subject: Float, baseline: Float
    private let onFire: () -> Void
    private var finish: CheckedContinuation<Bool, Never>?
    private var origin: simd_float4x4?
    private var tracked = 0, held = 0
    private var shots: [String: [String: Any]] = [:]
    private var doneAt: Date?

    init(dir: URL, subjectM: Float, onFire: @escaping () -> Void) {
        self.dir = dir
        subject = min(max(subjectM, 0.3), 20)
        baseline = min(max(subject / 15, 0.03), 0.12)          // about a fifteenth of the distance
        self.onFire = onFire
        super.init()
    }

    /// Runs the capture: true when both side frames were taken (two minutes at most).
    func run() async -> Bool {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cfg = ARWorldTrackingConfiguration()
        cfg.isAutoFocusEnabled = true
        if let best = ARWorldTrackingConfiguration.supportedVideoFormats.max(by: { $0.imageResolution.width * $0.imageResolution.height < $1.imageResolution.width * $1.imageResolution.height }) {
            cfg.videoFormat = best
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { cfg.frameSemantics.insert(.sceneDepth) }
        session.delegate = self
        session.run(cfg, options: [.resetTracking, .removeExistingAnchors])
        Diagnostics.note(String(format: "parallax: subject %.2f m, baseline %.1f cm, LiDAR %@", subject, baseline * 100,
                                ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) ? "yes" : "no"))
        let ok = await withCheckedContinuation { c in
            finish = c
            DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in self?.end(false) }
        }
        session.pause()
        if ok { writeMeta() }
        Diagnostics.note("parallax: \(ok ? "done" : "not finished"); frames " + shots.keys.sorted().joined(separator: ", "))
        return ok
    }

    func cancel() { end(false) }

    private func end(_ ok: Bool) {
        guard let f = finish else { return }
        finish = nil
        if !ok { phase = .failed }
        f.resume(returning: ok)
    }

    // MARK: tracking and guidance

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        MainActor.assumeIsolated { self.update(frame) }
    }

    private func update(_ frame: ARFrame) {
        guard finish != nil else { return }
        let cam = frame.camera
        guard case .normal = cam.trackingState else {
            tracked = 0
            hint = origin == nil ? "finding the room… move a little" : "hold on: finding the room again"
            return
        }
        // the first poses jump about while tracking settles: half a second before the hero's place is fixed
        if origin == nil {
            tracked += 1
            if tracked < 15 { hint = "hold steady…"; return }
            origin = cam.transform
            save(frame, "centre")
            phase = .left
        }
        guard let o = origin else { return }
        if phase == .done {
            if let t = doneAt, Date().timeIntervalSince(t) > 0.5 { end(true) }
            return
        }
        let side: Float = phase == .left ? -1 : 1
        // left and right are the room's, whichever way the phone is held: along the level line across the view
        let f = -simd_make_float3(o.columns.2)
        var r = simd_normalize(simd_cross(f, SIMD3(0, 1, 0)))
        if !r.x.isFinite { r = simd_make_float3(o.columns.0) }
        let ot = simd_make_float3(o.columns.3)
        var target = o
        target.columns.3 = SIMD4(ot + side * baseline * r, 1)
        // how far off: across, up, along the view (back positive), and the turn
        let pt = simd_make_float3(cam.transform.columns.3), tt = simd_make_float3(target.columns.3)
        let e = pt - tt
        let ex = simd_dot(e, r), ey = simd_dot(e, simd_normalize(simd_cross(r, f))), ez = -simd_dot(e, f)
        let lateral = hypot(ex, ey)
        let turn = Self.angle(target, cam.transform)
        let onIt = lateral < 0.015 && abs(ez) < 0.04 && turn < 5
        closeness = min(max(1 - lateral / baseline, 0), 1) * (turn < 5 ? 1 : 0.6)
        // the way to go, as the photographer sees it (the move in the view's own axes, held upright)
        let v = cam.viewMatrix(for: .portrait) * SIMD4(-e, 0)
        if onIt { hint = "hold…" }
        else if lateral >= 0.015 { hint = (abs(v.x) > abs(v.y) ? (v.x > 0 ? "→" : "←") : (v.y > 0 ? "↑" : "↓")) + String(format: "  %.1f cm", lateral * 100) }
        else if abs(ez) >= 0.04 { hint = ez > 0 ? "a little closer" : "a little back" }
        else { hint = "turn back toward the subject" }
        // the ghost: the camera at the target, the frame it should see, the subject
        let green = Color(red: 0.45, green: 0.95, blue: 0.70).opacity(0.85)
        let cream = Color(red: 1.0, green: 0.92, blue: 0.80).opacity(0.55)
        let c = Double(closeness * closeness)
        let frameColour = onIt ? green : Color(red: 1.0 - 0.55 * c, green: 0.80 + 0.15 * c, blue: 0.55 + 0.15 * c).opacity(0.8)
        let tx = 1 / cam.projectionMatrix.columns.0.x, ty = 1 / cam.projectionMatrix.columns.1.y
        var out: [(CGPoint, CGPoint, Color)] = []
        func add(_ segs: [(SIMD3<Float>, SIMD3<Float>)], _ col: Color) {
            for (a, b) in segs {
                let pa = cam.projectPoint(a, orientation: .portrait, viewportSize: viewport)
                let pb = cam.projectPoint(b, orientation: .portrait, viewportSize: viewport)
                if Self.inFront(a, cam), Self.inFront(b, cam) { out.append((pa, pb, col)) }
            }
        }
        add(ghostCamera(target, o), onIt ? green : cream)
        add(targetFrame(target, tx, ty), frameColour)
        add(dashedCircle(o, subject, tx * subject * 0.12), cream)
        lines = out
        if onIt { held += 1 } else { held = 0 }
        if held >= 4 {
            held = 0
            save(frame, phase == .left ? "left" : "right")
            onFire()
            if phase == .left { phase = .right } else { phase = .done; hint = "done"; doneAt = Date() }
        }
    }

    private static func inFront(_ p: SIMD3<Float>, _ cam: ARCamera) -> Bool {
        let v = cam.transform.inverse * SIMD4(p, 1)
        return v.z < -0.01
    }

    /// The turn between two orientations, degrees.
    private static func angle(_ a: simd_float4x4, _ b: simd_float4x4) -> Float {
        let qa = simd_quatf(a), qb = simd_quatf(b)
        return 2 * acos(min(abs(simd_dot(qa.vector, qb.vector)), 1)) * 180 / .pi
    }

    // MARK: the wireframes (world space), as Vintage Click's camera wireframe

    private func at(_ p: simd_float4x4, _ v: SIMD3<Float>) -> SIMD3<Float> { simd_make_float3(p * SIMD4(v, 1)) }

    /// A small camera body at the target: a box behind the lens, the lens ring, its line of sight.
    private func ghostCamera(_ t: simd_float4x4, _ o: simd_float4x4) -> [(SIMD3<Float>, SIMD3<Float>)] {
        let w: Float = 0.07, hh: Float = 0.045, d: Float = 0.035
        let corners: [(Float, Float)] = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
        let front = corners.map { SIMD3($0.0 * w / 2, $0.1 * hh / 2, 0) }, back = corners.map { SIMD3($0.0 * w / 2, $0.1 * hh / 2, d) }
        var segs: [(SIMD3<Float>, SIMD3<Float>)] = []
        for i in 0..<4 {
            segs.append((at(t, front[i]), at(t, front[(i + 1) % 4]))); segs.append((at(t, back[i]), at(t, back[(i + 1) % 4])))
            segs.append((at(t, front[i]), at(t, back[i])))
        }
        let r = hh * 0.4
        for k in 0..<16 {
            let a0 = Float(k) / 16 * 2 * .pi, a1 = Float(k + 1) / 16 * 2 * .pi
            segs.append((at(t, SIMD3(r * cos(a0), r * sin(a0), -0.004)), at(t, SIMD3(r * cos(a1), r * sin(a1), -0.004))))
        }
        segs.append((at(t, SIMD3(0, 0, -0.004)), at(o, SIMD3(0, 0, -subject))))
        return segs
    }

    /// The frame the target view should see, at the subject's distance: it closes on the finder's edges.
    private func targetFrame(_ t: simd_float4x4, _ tx: Float, _ ty: Float) -> [(SIMD3<Float>, SIMD3<Float>)] {
        let x = tx * subject * 0.9, y = ty * subject * 0.9, z = -subject
        let c = [SIMD3(-x, -y, z), SIMD3(x, -y, z), SIMD3(x, y, z), SIMD3(-x, y, z)]
        return (0..<4).map { (at(t, c[$0]), at(t, c[($0 + 1) % 4])) }
    }

    /// A dashed ring round the subject, facing the hero camera (as the game marks a light's target).
    private func dashedCircle(_ o: simd_float4x4, _ dist: Float, _ r: Float) -> [(SIMD3<Float>, SIMD3<Float>)] {
        stride(from: 0, to: 36, by: 2).map { k in
            let a0 = Float(k) / 36 * 2 * .pi, a1 = Float(k + 1) / 36 * 2 * .pi
            return (at(o, SIMD3(r * cos(a0), r * sin(a0), -dist)), at(o, SIMD3(r * cos(a1), r * sin(a1), -dist)))
        }
    }

    // MARK: saving

    private func save(_ frame: ARFrame, _ name: String) {
        let cam = frame.camera
        let pb = frame.capturedImage
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let k = cam.intrinsics
        let t = cam.transform
        var meta: [String: Any] = [
            "file": "\(name).jpg", "width": w, "height": h, "timestampNs": Int64(frame.timestamp * 1e9),
            "focal": [k.columns.0.x, k.columns.1.y], "principal": [k.columns.2.x, k.columns.2.y],
            "pose": (0..<4).flatMap { c in (0..<4).map { r in t[c][r] } },
        ]
        // the LiDAR's depth where the phone has it (16-bit millimetres and an 8-bit confidence, as ARCore's)
        if let sd = frame.sceneDepth {
            let (bytes, dw, dh) = Self.depth16(sd.depthMap)
            try? bytes.write(to: dir.appendingPathComponent("\(name).depth16"))
            meta["depth16"] = ["width": dw, "height": dh, "rowStride": dw * 2]
            if let cm = sd.confidenceMap {
                let (cb, cw, ch) = Self.conf8(cm)
                try? cb.write(to: dir.appendingPathComponent("\(name).conf8"))
                meta["conf8"] = ["width": cw, "height": ch, "rowStride": cw]
            }
        }
        shots[name] = meta
        let url = dir.appendingPathComponent("\(name).jpg")
        let image = CIImage(cvPixelBuffer: pb)
        DispatchQueue.global(qos: .userInitiated).async {
            if let cs = CGColorSpace(name: CGColorSpace.sRGB),
               let data = CIContext().jpegRepresentation(of: image, colorSpace: cs, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92]) {
                try? data.write(to: url)
            }
        }
        Diagnostics.note(String(format: "parallax: %@ frame %dx%d at %.3f, %.3f, %.3f", name, w, h, t.columns.3.x, t.columns.3.y, t.columns.3.z))
    }

    private static func depth16(_ pb: CVPixelBuffer) -> (Data, Int, Int) {
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        var out = Data(count: w * h * 2)
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return (out, w, h) }
        out.withUnsafeMutableBytes { o in
            let dst = o.bindMemory(to: UInt16.self)
            for y in 0..<h {
                let src = (base + y * row).assumingMemoryBound(to: Float32.self)
                for x in 0..<w { let m = src[x]; dst[y * w + x] = m.isFinite ? UInt16(min(max(m * 1000, 0), 65535)) : 0 }
            }
        }
        return (out, w, h)
    }

    private static func conf8(_ pb: CVPixelBuffer) -> (Data, Int, Int) {
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        var out = Data(count: w * h)
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return (out, w, h) }
        out.withUnsafeMutableBytes { o in
            let dst = o.bindMemory(to: UInt8.self)
            for y in 0..<h { let src = (base + y * row).assumingMemoryBound(to: UInt8.self); for x in 0..<w { dst[y * w + x] = UInt8(min(Int(src[x]) * 127, 255)) } }
        }
        return (out, w, h)
    }

    private func writeMeta() {
        let j: [String: Any] = ["subjectM": subject, "baselineM": baseline, "frames": shots]
        try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted]).write(to: dir.appendingPathComponent("parallax.json"))
    }
}

/// The finder while a parallax capture runs: ARKit's view, the ghost's wireframes, the step, the
/// hint, and a cancel; the first time, a note on what it's for.
struct ParallaxFinder: View {
    @ObservedObject var pc: ParallaxCapture
    let introSeen: Bool
    let dismissIntro: () -> Void

    var body: some View {
        GeometryReader { g in
            ZStack {
                ARCameraView(session: pc.session).onAppear { pc.viewport = g.size }
                Canvas { ctx, _ in
                    for (a, b, col) in pc.lines {
                        var p = Path(); p.move(to: a); p.addLine(to: b)
                        ctx.stroke(p, with: .color(col.opacity(0.35)), lineWidth: 4)       // the glow
                        ctx.stroke(p, with: .color(col), lineWidth: 1.1)                 // the core
                    }
                }
                .allowsHitTesting(false)
                VStack {
                    HStack {
                        Text(step).font(.custom("Jost", size: 12)).kerning(2).foregroundColor(Color(hex: 0xFFEBCC))
                        Spacer()
                        Button { pc.cancel() } label: { Text("✕").font(.system(size: 18)).foregroundColor(Color(hex: 0xFFEBCC)).padding(6) }.buttonStyle(.plain)
                    }
                    Spacer()
                    Text(pc.hint).font(.custom("Jost", size: 15)).foregroundColor(Color(hex: 0xFFEBCC)).padding(.bottom, 14)
                }
                .padding(12)
                if !introSeen {
                    Text("PARALLAX\n\nGlide the camera to the ghost on the left, then on the right: each frame is taken by itself when you line up. The three views measure the scene's depth, so the blur falls where it should.\n\nTurn parallax off with the PRLX slide for moving subjects and quick shots.\n\ntap to close")
                        .font(.custom("Jost", size: 12)).foregroundColor(Palette.cream).padding(16)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(hex: 0x141312, alpha: 0.9)))
                        .padding(20)
                        .onTapGesture(perform: dismissIntro)
                }
            }
            .background(Color.black)
            .onChange(of: g.size) { _, s in pc.viewport = s }
        }
    }

    private var step: String {
        switch pc.phase {
        case .left: return "1 / 2 · LEFT"
        case .right: return "2 / 2 · RIGHT"
        case .done: return "PARALLAX ✓"
        default: return "PARALLAX"
        }
    }
}

/// ARKit's camera feed, from its session.
struct ARCameraView: UIViewRepresentable {
    let session: ARSession
    func makeUIView(context: Context) -> ARSCNView {
        let v = ARSCNView(frame: .zero)
        v.session = session
        v.automaticallyUpdatesLighting = false
        v.rendersCameraGrain = false
        return v
    }
    func updateUIView(_ v: ARSCNView, context: Context) {}
}
#endif
