import SwiftUI

// The deck's controls (Android 0.1.15 CameraScreen), each a Chassis.metal surface in the shared studio.

/// The film winder: steel, a flat lever bar with a small engraved circle and an arrow, a knurled
/// rim; it turns 240 degrees a frame (counter-clockwise on screen) as the film winds on.
struct FilmWinder: View {
    let frame: Int
    /// The film's run out: the crank stops short (Android 0.1.21).
    var ended = false
    let onTap: () -> Void
    @State private var turn: Double = 0
    var body: some View {
        ZStack {
            DeckShadow()
            Knob(angle: turn)
        }
        .contentShape(Circle())
        .onTapGesture(perform: onTap)
        .onAppear { turn = Double(frame) * 240 - (ended ? 160 : 0) }
        .onChange(of: frame) { _, f in withAnimation(.timingCurve(0.4, 0, 0.2, 1, duration: 0.6).delay(0.5)) { turn = Double(f) * 240 - (ended ? 160 : 0) } }
        .onChange(of: ended) { _, e in withAnimation(.timingCurve(0.4, 0, 0.2, 1, duration: 0.6).delay(0.5)) { turn = Double(frame) * 240 - (e ? 160 : 0) } }
    }
    private struct Knob: View, Animatable {
        var angle: Double
        var animatableData: Double { get { angle } set { angle = newValue } }
        @ObservedObject var env = ChassisEnv.shared
        var body: some View {
            GeometryReader { g in
                Rectangle().fill(env.shader("filmWinder", g.size, [.float(Float(angle * .pi / 180))]))
            }
        }
    }
}

/// The film plane mark: a circle with a line through it, engraved and filled black, by the winder.
struct FilmPlaneMark: View {
    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2), r = size.height * 0.30
            for (col, dy) in [(Color.white.opacity(0.35), 0.6), (Color(hex: 0x121212), 0.0)] {
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y + dy - r, width: 2 * r, height: 2 * r)), with: .color(col), lineWidth: 1.3)
                var l = Path(); l.move(to: CGPoint(x: 0, y: c.y + dy)); l.addLine(to: CGPoint(x: size.width, y: c.y + dy))
                ctx.stroke(l, with: .color(col), lineWidth: 1.3)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The light table seen through a waist-level viewer: the latest print (or its darkroom timer)
/// under glass, in a chamfered stainless bezel with rounded corners.
struct WaistLevelViewer: View {
    let print: CGImage?
    let developing: (start: Date, set: Float)?
    let onOpen: () -> Void
    @ObservedObject var env = ChassisEnv.shared
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height, hh = h / 2
            ZStack {
                ZStack {
                    Color(hex: 0x0B0A09)
                    if let d = developing {
                        DarkroomTimerView(start: d.start, set: d.set).padding(4).background(DarkroomTimer.frameBlack)
                    } else if let p = print {
                        Image(decorative: p, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    }
                    RadialGradient(stops: [.init(color: .clear, location: 0.55), .init(color: .black.opacity(0.55), location: 1)],
                                   center: .center, startRadius: 0, endRadius: max(w, h) * 0.75 * 0.62)
                }
                .frame(width: w * 0.75, height: h * 0.75)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                Rectangle().fill(env.shader("viewerBezel", g.size, [.float2(Float(w * 0.37 / hh), Float(h * 0.37 / hh)), .float(Float(h * 0.10 / hh))]))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
    }
}

/// A small polished steel sphere button: the depth-of-field preview while held.
struct DofSphere: View {
    let held: Bool
    let onHeld: (Bool) -> Void
    @ObservedObject var env = ChassisEnv.shared
    var body: some View {
        // the ball in a round inset, as the parallax slide's slot but a circle (Android 0.1.19)
        ZStack {
            GeometryReader { g in Rectangle().fill(env.shader("roundInset", g.size)) }.frame(width: 24, height: 24)
            GeometryReader { g in Rectangle().fill(env.shader("sphereButton", g.size, [.float(held ? 1 : 0)])) }
                .frame(width: 18, height: 18)
                .scaleEffect(held ? 0.94 : 1)
        }
        .frame(width: 24, height: 24)
        .contentShape(Rectangle().inset(by: -8))
        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in if !held { onHeld(true) } }.onEnded { _ in onHeld(false) })
    }
}

/// The shutter release: a mirror stainless soft release (stepped collar, dished face, threaded
/// socket), with a soft drop shadow away from the light; it sinks as it's pressed.
struct SoftShutterRelease: View {
    let busy: Bool
    let release: () -> Void
    var body: some View {
        Button(action: release) { EmptyView() }.buttonStyle(Press(busy: busy)).frame(width: 92, height: 92)
    }
    private struct Press: ButtonStyle {
        let busy: Bool
        @ObservedObject var env = ChassisEnv.shared
        func makeBody(configuration: Configuration) -> some View {
            let p: Float = configuration.isPressed ? 1 : 0
            ZStack {
                DeckShadow().frame(width: 64, height: 64)
                // (the collar stays put: only the button inside it sinks, in the shader)
                GeometryReader { g in Rectangle().fill(env.shader("softRelease", g.size, [.float(p)])) }
                    .frame(width: 64, height: 64)
            }
            .contentShape(Circle())
        }
    }
}

/// The frame counter on the deck: its dial under a crystal in a steel bezel.
struct DeckFrameCounter: View {
    let shot: Int
    let total: Int
    @ObservedObject var env = ChassisEnv.shared
    var body: some View {
        ZStack {
            DeckShadow()
            FrameCounter(shot: shot, total: total).frame(width: 46, height: 46).scaleEffect(46 / 48)
            GeometryReader { g in Rectangle().fill(env.shader("glassWindow", g.size, [.float(1), .float(1)])) }
        }
        .frame(width: 46, height: 46)
    }
}

/// The depth slide: a flush LED over a slide cut into the steel, its ball at one of the stops:
/// left OFF, then LIDR (a LiDAR phone's: the LED amber) and PRLX (the glide: the LED green). Tap a
/// stop to move there. The slot's shader is drawn upright and turned a quarter, so it gets the
/// world's up and the light turned back; its ball is the DOF button's steel sphere drawn upright on
/// top, so the two balls are alike.
struct DepthSlide: View {
    let stops: [DepthMode]
    let mode: DepthMode
    let set: (DepthMode) -> Void
    @ObservedObject var env = ChassisEnv.shared
    @State private var knob: CGFloat = -1
    private func at(_ m: DepthMode) -> CGFloat {
        guard let i = stops.firstIndex(of: m), stops.count > 1 else { return -1 }
        return -1 + 2 * CGFloat(i) / CGFloat(stops.count - 1)
    }
    var body: some View {
        let lit: Float = mode == .off ? 0 : 1, amber: Float = mode == .lidar ? 1 : 0
        let glow = mode == .lidar ? Color(hex: 0xF0A030) : Color(hex: 0x3CE07A)
        VStack(spacing: 5) {
            GeometryReader { g in Rectangle().fill(env.shader("flushLED", g.size, [.float(lit), .float(amber)])) }
                .frame(width: 10, height: 10)
                .background(Circle().fill(RadialGradient(stops: [.init(color: glow.opacity(0.22 * Double(lit)), location: 0),
                                                                 .init(color: glow.opacity(0.06 * Double(lit)), location: 0.5),
                                                                 .init(color: .clear, location: 1)], center: .center, startRadius: 0, endRadius: 14)).frame(width: 28, height: 28))
            ZStack {
                GeometryReader { g in
                    // (uKnob 50: the slot's own ball off out of sight)
                    Rectangle().fill(env.shader("slideSwitch", g.size, [.float(50)],
                                                light: SIMD2(-env.light.y, env.light.x), up: SIMD2(-env.up.y, env.up.x)))
                }
                .frame(width: 24, height: 40)
                .rotationEffect(.degrees(90))
                .frame(width: 40, height: 24)
                GeometryReader { g in Rectangle().fill(env.shader("sphereButton", g.size, [.float(0)])) }
                    .frame(width: 18, height: 18)
                    .offset(x: 9.4 * knob)
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { t in
                // the stop nearest where it was tapped along the slot (a tap on the ball itself: the next one)
                let x = (t.location.x - 20) / 9.4
                var best = stops.min { abs(at($0) - x) < abs(at($1) - x) } ?? mode
                if best == mode, let i = stops.firstIndex(of: mode) { best = stops[(i + 1) % stops.count] }
                set(best)
            })
        }
        .contentShape(Rectangle())
        .onAppear { knob = at(mode) }
        .onChange(of: mode) { _, m in withAnimation(.spring(response: 0.25, dampingFraction: 0.6)) { knob = at(m) } }
        .onChange(of: stops) { _, _ in knob = at(mode) }
    }
}

/// The film speed (the rated EI, to the nearest standard speed) on a drum turning behind a pill of
/// glass in a steel bezel, under the shutter release (Android 0.1.18).
struct IsoDrum: View {
    let ei: Float
    @ObservedObject var env = ChassisEnv.shared
    @State private var roll: Double = 0
    private static let speeds = [6, 12, 20, 25, 40, 50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 3200, 6400, 12800]
    private var idx: Int { Self.speeds.indices.min { abs(log(Float(Self.speeds[$0])) - log(max(ei, 1))) < abs(log(Float(Self.speeds[$1])) - log(max(ei, 1))) } ?? 0 }
    var body: some View {
        ZStack {
            Drum(roll: roll)
                .padding(.horizontal, 4).padding(.vertical, 3)
                .background(Color(hex: 0x111110))
                .clipShape(Capsule())
                .padding(.horizontal, 4).padding(.vertical, 3)
            GeometryReader { g in Rectangle().fill(env.shader("glassWindow", g.size, [.float(0), .float(0)])) }
        }
        .frame(width: 58, height: 20)
        .allowsHitTesting(false)
        .onAppear { roll = Double(idx) }
        .onChange(of: idx) { _, v in withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) { roll = Double(v) } }
    }
    private struct Drum: View, Animatable {
        var roll: Double
        var animatableData: Double { get { roll } set { roll = newValue } }
        var body: some View {
            Canvas { ctx, size in
                let i = Int(roll.rounded())
                for k in (i - 2)...(i + 2) where k >= 0 && k < IsoDrum.speeds.count {
                    let off = Double(k) - roll
                    if abs(off) > 1.3 { continue }
                    let ang = off * 58 * .pi / 180
                    var g = ctx
                    g.opacity = max(cos(ang), 0)
                    g.translateBy(x: size.width / 2, y: size.height / 2 + sin(ang) * size.height * 1.3)
                    g.scaleBy(x: 1, y: max(cos(ang), 0.05))
                    g.draw(Text("\(IsoDrum.speeds[k])").font(.custom("Jost", size: 8).weight(.bold)).kerning(0.6).foregroundColor(Color(hex: 0xEDE6D8)), at: .zero)
                }
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(Gradient(stops: [
                    .init(color: .black.opacity(0.85), location: 0), .init(color: .clear, location: 0.36),
                    .init(color: .clear, location: 0.64), .init(color: .black.opacity(0.85), location: 1)]),
                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            }
        }
    }
}
