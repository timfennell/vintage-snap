import SwiftUI
import simd

/// The camera body (Android ui/CameraScreen.kt): the top plate (what's mounted and loaded,
/// the frame counter), the finder with the lens's own field of view in 3:2, the LED readout,
/// the lens barrel's focus and aperture rings and the shutter dial, and the deck.
struct BodyView: View {
    @StateObject private var model = BodyModel()
    @State private var sheet: Sheet? = ProcessInfo.processInfo.environment["VS_SHEET"].flatMap {
        ["bag": Sheet.bag, "film": .film, "lighttable": .lightTable, "bagfilm": .bagFilm][$0]
    }
    /// The mirror's swing as seen through the finder (0 down, 1 up) and the finder's shake as it slaps.
    @State private var mirror: CGFloat = 0
    @State private var shake: CGFloat = 0
    @State private var slap: CGFloat = 0
    @ObservedObject private var env = ChassisEnv.shared
    @ObservedObject private var thumbs = ThumbTick.shared     // the corner's print, when its thumbnail arrives
    @State private var lastDrag: CGPoint?
    @State private var lastPinch: CGFloat = 1
    @State private var travelled: CGFloat = 0
    @Environment(\.scenePhase) private var scenePhase
    private let feel = Feel.shared

    enum Sheet: Identifiable { case bag, bagFilm, film, lightTable; var id: Int { hashValue } }

    var body: some View {
        let b = model
        let lens = b.lens
        VStack(spacing: 0) {
            topPlate(b, lens)
            // drawn above the rings and the readouts below it (Android 96d6f7e): its glow is added
            // light, so it runs on over the focus ring's upper edge instead of stopping at it
            finder(b, lens).padding(.horizontal, 6).zIndex(1)
            leds(b, lens).padding(.vertical, 6)
            #if !targetEnvironment(macCatalyst)
            if b.calibration != nil { CalibrationBanner(model: b).padding(.horizontal, 10).padding(.bottom, 6) }
            #endif
            if let m = b.message {
                Text(m).font(.custom("Jost", size: 12)).foregroundColor(Palette.led).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
            }
            rings(b, lens)
            deck(b)
        }
        .background(Palette.leather.ignoresSafeArea())
        .frame(maxWidth: 460)                      // a phone's proportions on a wide screen
        .frame(maxWidth: .infinity)
        .background(Palette.leather.ignoresSafeArea())
        // the film's run out: after a moment, the film shelf (once a roll)
        .onChange(of: b.rollEnded) { _, ended in
            guard ended, !b.endOffered else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                if b.rollEnded && !b.endOffered { b.endOffered = true; sheet = .film }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            #if !targetEnvironment(macCatalyst)
            // the camera stops in the background and starts again on return (Android 0.1.7)
            if phase == .background { b.rig.pause() } else if phase == .active { b.rig.resume() }
            #endif
        }
        .task {
            #if targetEnvironment(macCatalyst)
            b.loadTestRoll()
            #else
            await b.startCamera()
            #endif
            env.start(frames: b.finderFrames)
        }
        .fullScreenCover(item: $sheet) { s in
            switch s {
            case .bag: BagSheet(model: b) { sheet = nil }
            case .bagFilm: BagSheet(model: b, startShelf: "Film") { sheet = nil }
            case .film: FilmSheet(model: b) { sheet = nil }
            case .lightTable: LightTable(model: b) { sheet = nil }
            }
        }
    }

    private func liveFrames(_ b: BodyModel) -> LiveFrames? {
        #if targetEnvironment(macCatalyst)
        return b.testLive.texture == nil ? nil : b.testLive   // the test frame, once it's loaded
        #else
        return b.rig.live
        #endif
    }

    // ---- top plate: what's mounted and loaded, the frame counter ----
    private func topPlate(_ b: BodyModel, _ lens: Lens) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(lens.name).font(.custom("Jost", size: 14).weight(.semibold)).foregroundColor(Palette.cream)
                if b.filter.group == "none" {
                    Text(lens.inspiredBy).font(.custom("Jost", size: 10)).foregroundColor(Palette.dim).lineLimit(1)
                } else {
                    Text("+ \(b.filter.name)").font(.custom("Jost", size: 10)).foregroundColor(Palette.amber).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle()).onTapGesture { sheet = .bag }
            VStack(alignment: .trailing, spacing: 1) {
                Text(b.stock.name).font(.custom("Jost", size: 12)).foregroundColor(Palette.amber)
                Text(String(format: "EI %d%@ · RAW · ", Int(b.ratedEI), b.push != 0 ? String(format: " (%+d)", b.push) : "") + (b.framing?.mpLabel ?? "0.0 MP"))
                    .font(.custom("Jost", size: 10)).foregroundColor(Palette.dim)
            }
            .contentShape(Rectangle()).onTapGesture { sheet = .film }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    // ---- the finder: the lens's own field of view, 2:3 held upright ----
    private func finder(_ b: BodyModel, _ lens: Lens) -> some View {
        GeometryReader { geo in
            let w = min(geo.size.width, geo.size.height * 2 / 3), h = w * 3 / 2
            ZStack {
                Color.black.opacity(b.live == nil && liveFrames(b) == nil ? 1 : 0)
                GroundGlass()
                if b.framing == nil {
                    Text("no camera on this phone frames this lens").font(.custom("Jost", size: 13)).foregroundColor(Palette.dim).padding()
                }
                // through the filter: the finder sees its colour (the meter makes up the light)
                if b.filter.group != "none" {
                    let t = b.filter.transmission, tl = max(simd_dot(t, SIMD3<Float>(0.2126, 0.7152, 0.0722)), 1e-4)
                    Color(red: Double(min(t.x / tl, 1)), green: Double(min(t.y / tl, 1)), blue: Double(min(t.z / tl, 1))).blendMode(.multiply)
                }
                FinderOverlay(fx: CGFloat(b.focusX), fy: CGFloat(b.focusY))
                if lens.tiltRange != nil { SharpBand(model: b) }
                if lens.shiftRange != nil { ShiftGuides() }
                if let ev = b.sceneEV { MeterCard(setPos: b.shutterPos, meterPos: b.meteredShutterPos(ev)) }
                #if targetEnvironment(macCatalyst)
                VStack {
                    HStack(spacing: 14) {
                        Button("◀") { b.stepFrame(-1) }
                        Text(b.frames.isEmpty ? "no test roll" : "test frame \(b.frameIndex + 1) / \(b.frames.count)")
                        Button("▶") { b.stepFrame(1) }
                    }
                    .font(.custom("Jost", size: 12)).foregroundColor(Palette.cream.opacity(0.8)).buttonStyle(.plain)
                    .padding(.horizontal, 10).padding(.vertical, 4).background(Capsule().fill(.black.opacity(0.45))).padding(.top, 8)
                    Spacer()
                }
                #endif
                #if !targetEnvironment(macCatalyst)
                // a parallax capture: ARKit's view and the ghost to glide to
                if let pc = b.parallax { ParallaxFinder(pc: pc, introSeen: b.parallaxIntroSeen) { b.dismissParallaxIntro() } }
                #endif
                // the mirror's edge crossing the screen as it swings: HOLD STEADY while it's up
                if mirror > 0 { MirrorShade(m: mirror) }
                // HOLD STEADY slaps into place with the mirror: in a touch large, landing with a bounce
                if mirror > 0.5 || b.sweeping {
                    Text("HOLD STEADY").font(.custom("Jost", size: 17).weight(.bold)).kerning(3).foregroundColor(Palette.led)
                        .scaleEffect(1.35 - 0.35 * slap).opacity(min(slap * 3, 1))
                        .onAppear { slap = 0; withAnimation(.interpolatingSpring(stiffness: 900, damping: 2 * 0.42 * 30)) { slap = 1 } }
                }
            }
            .frame(width: w, height: h)
            .offset(y: shake)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            // the picture through the eyepiece, and its light blooming out over the body round the glass
            .background(EyepieceFinder(picture: b.live, margin: 180, movement: FinderMovement(
                keystone: Movements.keystone(lens, SIMD2(b.shiftX, b.shiftY)),
                tiltD: Movements.tiltDioptres(lens, SIMD2(b.tiltX, b.tiltY)),
                focus: SIMD2(b.focusX, b.focusY), focalMM: lens.focalMM, fNumber: b.fNumber,
                focusM: b.focusM, dofPreview: b.dofPreview, maxAperture: lens.maxAperture,
                breathe: b.breathing(crop: b.framing?.crop ?? 1),
                effects: b.filter.hasEffect ? [Float(b.filter.starPoints) / 2, b.filter.starStrength, b.filter.spectral ? 1 : 0,
                                               b.filter.glow, b.filter.soften, b.filter.veil] : [0, 0, 0, 0, 0, 0]), live: liveFrames(b), depth: b.liveDepth)
                .padding(-180).allowsHitTesting(false))
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { t in
                b.tapFocus(Float(t.location.x / w), Float(t.location.y / h)); feel.tick()
            })
            .simultaneousGesture(movementDrag(b, lens, w, h))
            .simultaneousGesture(MagnifyGesture().onChanged { g in
                // two fingers pinch a tilt lens's sharp band narrower or wider
                let f = Float(g.magnification / max(lastPinch, 0.01)); lastPinch = g.magnification
                b.scaleTilt(1 / f)
            }.onEnded { _ in lastPinch = 1 })
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    /// A drag over the finder moves a lens that moves: round the focus point it steers a tilt lens's
    /// plane (out and in: tilt more and less); a shift lens rises, falls and slides.
    private func movementDrag(_ b: BodyModel, _ lens: Lens, _ w: CGFloat, _ h: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { g in
                guard lens.tiltRange != nil || lens.shiftRange != nil else { return }
                let prev = lastDrag ?? g.startLocation
                lastDrag = g.location
                let d = CGPoint(x: g.location.x - prev.x, y: g.location.y - prev.y)
                if lens.tiltRange != nil {
                    let c = CGPoint(x: CGFloat(b.focusX) * w, y: CGFloat(b.focusY) * h)
                    let now = CGPoint(x: g.location.x - c.x, y: g.location.y - c.y), was = CGPoint(x: now.x - d.x, y: now.y - d.y)
                    if hypot(now.x, now.y) > 8 && hypot(was.x, was.y) > 8 {
                        var da = atan2(now.y, now.x) - atan2(was.y, was.x)
                        if da > .pi { da -= 2 * .pi }; if da < -.pi { da += 2 * .pi }
                        b.steerTilt(dAngle: Float(da), dRadius: Float((hypot(now.x, now.y) - hypot(was.x, was.y)) / w), fingerAngle: Float(atan2(now.y, now.x)))
                    }
                } else {
                    b.moveShift(Float(d.x / w), Float(d.y / h))
                }
                travelled += hypot(d.x, d.y)
                if travelled > 40 { travelled = 0; feel.tick() }
            }
            .onEnded { _ in lastDrag = nil; travelled = 0 }
    }

    // ---- LED readout under the finder ----
    private func leds(_ b: BodyModel, _ lens: Lens) -> some View {
        let shown = b.focusM ?? b.subjectM
        let dist: String = {
            guard let m = shown else { return "---" }
            if m.isInfinite { return "∞" }
            return m < 10 ? String(format: "%.2f", m) : (m < 100 ? String(format: "%.1f", m) : String(format: "%.0f", m))
        }()
        return HStack {
            // aperture and shutter as the rings' engraved marks (they click); the focus distance isn't quantised
            let stops = lens.apertureStops
            Spacer(); SevenSegment(value: fLabel(stops[min(max(Int(b.aperturePos.rounded()), 0), stops.count - 1)]), cells: 3, prefix: "F")
            let sp = shutterSpeeds[min(max(Int(b.shutterPos.rounded()), 0), shutterSpeeds.count - 1)]
            Spacer(); SevenSegment(value: sp.seconds >= 0.5 ? String(format: "%.0f", sp.seconds) : String(format: "%.0f", 1 / sp.seconds), cells: 4, suffix: sp.seconds >= 0.5 ? "\"" : "")
            Spacer(); SevenSegment(value: dist, cells: 3, suffix: "m")
                #if !targetEnvironment(macCatalyst)
                // a long press calibrates this camera's focus (Android: the distance LED)
                .onLongPressGesture(minimumDuration: 0.6) {
                    if let cam = b.framing?.camera, b.rig.focusable(cam.id) { feel.click(); b.startCalibration(cam) }
                }
                #endif
            Spacer()
            if lens.tiltRange != nil {
                SevenSegment(value: String(format: "%.0f", hypot(b.tiltX, b.tiltY)), cells: 2, prefix: "T", suffix: "°").onTapGesture { b.centreMovements() }
            } else if lens.shiftRange != nil {
                SevenSegment(value: String(format: "%+.0f", b.shiftY), cells: 3, prefix: "S").onTapGesture { b.centreMovements() }
            } else {
                SevenSegment(value: b.focusM == nil ? "AF" : "MF", cells: 2)
            }
            // LiDAR measuring the scene with the next frame (a Pro iPhone's wide camera)
            if b.lidarLive {
                Text("LiDAR").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundColor(Color(hex: 0x3CFF7A))
                    .shadow(color: Color(hex: 0x3CFF7A).opacity(0.7), radius: 3)
            }
            Spacer(); SevenSegment(value: "\(b.framesShown)", cells: 2)
            Spacer()
        }
    }

    // ---- the lens barrel: focus ring (with the DoF scale), aperture ring, shutter dial ----
    private func rings(_ b: BodyModel, _ lens: Lens) -> some View {
        let marks = lens.focusMarks
        let shownM = b.focusM ?? b.subjectM ?? 3
        let focusBinding = Binding<Float>(get: { b.focusPos.isNaN ? lens.focusPosition(shownM) : b.focusPos }, set: { b.focusPos = $0 })
        // the finder's glow on the rings, by the scene's brightness, in tenths (the rings don't redraw at every flicker)
        let light = CGFloat(b.sceneEV.map { (min(max(($0 - 3) / 9, 0.15), 1) * 10).rounded() / 10 } ?? 0.3)
        return VStack(spacing: 2) {
            BarrelRing(labels: marks.map(mLabel), position: focusBinding, detents: false, onDetent: { feel.tick() },
                       onTap: { b.focusPos = .nan; feel.click() },
                       caption: b.focusPos.isNaN ? "FOCUS · AF (tap the finder)" : "FOCUS · tap ring for AF",
                       extraMarks: lens.dofMarks(fNumber: b.fNumber, focusM: shownM).map { ($0, Palette.orange) },
                       labelColor: { marks[$0].isInfinite ? Palette.orange : Palette.engraving }, finderLight: light, style: RingStyle.of(lens.name))
                .padding(.top, 4)
            BarrelRing(labels: lens.apertureStops.map(fLabel), position: Binding(get: { b.aperturePos }, set: { b.aperturePos = $0 }),
                       detents: true, onDetent: { feel.play(.aperture, volume: 0.6); feel.click() }, caption: "APERTURE",
                       labelColor: { $0 == 0 ? Palette.amber : Palette.engraving }, height: 52, spacing: 58, finderLight: light * 0.55, style: RingStyle.of(lens.name))
            BarrelRing(labels: shutterSpeeds.map(\.label), position: Binding(get: { b.shutterPos }, set: { b.shutterPos = $0 }),
                       detents: true, onDetent: { feel.play(.dial, volume: 0.7); feel.tick() }, caption: "SHUTTER",
                       labelColor: { shutterSpeeds[$0].seconds >= 1.0 / 30 ? Palette.orange : Palette.engraving },
                       height: 48, spacing: 54, knurled: false, finderLight: light * 0.30, style: RingStyle.of(lens.name))
        }
    }

    /// The depth slide's stops engraved under it, each word upright on its side under its own stop
    /// (engravings can't change, so each stop has its own; OFF, at the left, goes unmarked).
    @ViewBuilder private func depthLabels(_ stops: [DepthMode], _ cx: CGFloat, _ mid: CGFloat) -> some View {
        ForEach(Array(stops.enumerated()), id: \.offset) { i, m in
            if m != .off {
                let at = stops.count > 1 ? -1 + 2 * CGFloat(i) / CGFloat(stops.count - 1) : 0
                DeckLabel(text: m == .lidar ? "LIDR" : "PRLX")
                    .rotationEffect(.degrees(-90))
                    .position(x: cx + 9.4 * at, y: mid + 47)
            }
        }
    }

    /// The mirror (Android 0.1.12): up over 60 ms for the exposure, the dark edge sweeping up the
    /// glass; down again once the frame is taken (on the Mac: once the RAW is read) over 80 ms,
    /// rebounding once off its stop; each slap shakes the finder a little, a damped wobble.
    private func swingMirror() {
        let fastOutLinearIn = Animation.timingCurve(0.4, 0, 1, 1, duration: 0.06)
        Task { @MainActor in
            wobble([(-1.6, 0.025), (1.1, 0.06), (-0.5, 0.10), (0.2, 0.13), (0, 0.16)])
            withAnimation(fastOutLinearIn) { mirror = 1 }
            try? await Task.sleep(nanoseconds: 600_000_000)
            // the rangefinder sweep keeps the mirror up (hold steady)
            while model.sweeping { try? await Task.sleep(nanoseconds: 50_000_000) }
            wobble([(2.4, 0.07), (-1.7, 0.115), (1.0, 0.16), (-0.45, 0.205), (0.15, 0.235), (0, 0.26)])
            withAnimation(.timingCurve(0.4, 0, 1, 1, duration: 0.08)) { mirror = 0 }
            try? await Task.sleep(nanoseconds: 80_000_000)
            withAnimation(.timingCurve(0, 0, 0.2, 1, duration: 0.03)) { mirror = 0.16 }
            try? await Task.sleep(nanoseconds: 30_000_000)
            withAnimation(.timingCurve(0.4, 0, 1, 1, duration: 0.055)) { mirror = 0 }
        }
    }
    /// The finder's shake through keyframes (points, at seconds), linearly between them.
    private func wobble(_ keys: [(CGFloat, Double)]) {
        Task { @MainActor in
            var t = 0.0
            for (v, at) in keys {
                let d = at - t; t = at
                withAnimation(.linear(duration: d)) { shake = v }
                try? await Task.sleep(nanoseconds: UInt64(d * 1e9))
            }
        }
    }

    // ---- the deck ----
    /// The deck (Android 0.1.15): a brushed matte steel top plate. Left, the big film winder (the
    /// film plane mark beside it); then the parallax slide; in the middle a waist-level viewer onto
    /// the light table; on the right the frame counter over the DOF button, and the shutter release.
    private func deck(_ b: BodyModel) -> some View {
        GeometryReader { geo in
            let W = geo.size.width, H = geo.size.height, mid = H * 0.52
            ZStack(alignment: .topLeading) {
                Rectangle().fill(env.shader("brushedSteel", geo.size))
                // the edge where it meets the barrel: a dark seam and a faint lit lip
                VStack(spacing: 0) { Color.black.opacity(0.7).frame(height: 1); Color.white.opacity(0.25).frame(height: 0.5); Spacer() }
                FilmWinder(frame: b.counterShows, ended: b.rollEnded) { sheet = .film; feel.click() }
                    .frame(width: 92, height: 92).position(x: W * 0.125, y: mid)
                FilmPlaneMark().frame(width: 22, height: 14).position(x: W * 0.125 + 42, y: mid + 46)
                #if targetEnvironment(macCatalyst)
                // VS_SLIDE=off|lidar|parallax: the depth slide on the Mac, for checks
                if let m = ProcessInfo.processInfo.environment["VS_SLIDE"].flatMap(DepthMode.init) {
                    DepthSlide(stops: [.off, .lidar, .parallax], mode: m) { _ in }
                        .frame(width: 60, height: 48).position(x: W * 0.335, y: mid + 10.5)
                    depthLabels([.off, .lidar, .parallax], W * 0.335, mid)
                }
                #endif
                #if !targetEnvironment(macCatalyst)
                // the parallax slide (right for on), its LED over it, PRLX on DOF's line
                if b.parallaxAvailable {
                    DepthSlide(stops: b.depthStops, mode: b.depthMode) { m in b.setDepthMode(m); feel.click() }
                        .frame(width: 60, height: 48).position(x: W * 0.335, y: mid + 10.5)
                    depthLabels(b.depthStops, W * 0.335, mid)
                }
                #endif
                WaistLevelViewer(print: b.prints.first?.thumb(.small), developing: b.busy ? b.devStart.map { ($0, b.devSet) } : nil) { sheet = .lightTable }
                    .frame(width: 70, height: 100).position(x: W * 0.50, y: mid)
                DeckFrameCounter(shot: b.counterShows, total: b.stock.exposures)
                    .onTapGesture { sheet = .film }
                    .position(x: W * 0.69, y: mid - 28)
                DofSphere(held: b.dofPreview) { held in b.dofPreview = held; if held { feel.tick() } }
                    .position(x: W * 0.69, y: mid + 18)
                DeckLabel(text: "DOF").position(x: W * 0.69, y: mid + 42)
                SoftShutterRelease(busy: b.busy) {
                    guard !b.busy else { return }
                    b.shoot()
                    swingMirror()
                }
                .position(x: W * 0.865, y: mid - 14)
                // the film speed on its drum under the release
                IsoDrum(ei: b.ratedEI).position(x: W * 0.865, y: mid + 44)
            }
            .drawingGroup()     // one cached layer: not redrawn through the finder's every frame
        }
        .frame(height: 132)
    }
}
