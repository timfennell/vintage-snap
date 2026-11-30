import UIKit
import ImageIO
import SwiftUI

/// The light table, as in Vintage Click's ContactSheet (Android ui/LightTable.kt): the rolls cut
/// into strips of six laid upright on lit glass, light through the sprocket holes, the stock's
/// name and frame numbers printed in the rebate, dust on film and glass, keepers ringed in red
/// china marker. Pinch (or scroll-zoom) to look closer; from 2x the view is seen through a loupe.
/// Tap a frame to see it, hold to mark it.
struct LightTable: View {
    @ObservedObject var model: BodyModel
    let done: () -> Void
    @State private var scale: CGFloat = CGFloat(ProcessInfo.processInfo.environment["VS_LT_SCALE"].flatMap(Double.init) ?? 1)
    @State private var pan: CGSize = .zero
    @State private var baseScale: CGFloat = 1
    @State private var basePan: CGSize = .zero
    @State private var viewing: PrintEntry?
    /// Moved by hand: the table no longer follows the newest frame (until a newer one comes).
    @State private var centred = false
    @State private var lastNewest: String?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @ObservedObject private var thumbs = ThumbTick.shared

    #if targetEnvironment(macCatalyst)
    private static let emptyText = "Nothing developed yet."
    #else
    private static let emptyText = "Nothing in the Vintage Snap album yet."
    #endif

    private struct Layout {
        let mm: CGFloat, top: CGFloat
        /// Each strip's place, and each day's label: a day is a block of strips under its date,
        /// written on the glass (Android 0.1.9, a6200cb).
        var rects: [CGRect] = []
        var labels: [(at: CGPoint, text: String)] = []
        init(mm: CGFloat, top: CGFloat, strips: [Strip]) {
            self.mm = mm; self.top = top
            // Each day its own block, side by side along the table, oldest at the left (Android
            // a6200cb): within a day, masonry (each strip down the column that's shortest so far,
            // so short strips pack together), as many columns as keep the day about as tall as it
            // is wide, up to the four a screen holds.
            let cols = 4, dayLabel: CGFloat = 14
            let labelFont: UIFont = {
                let f = UIFont(name: "Jost", size: 4.2 * mm) ?? .systemFont(ofSize: 4.2 * mm)
                return f.fontDescriptor.withSymbolicTraits(.traitBold).map { UIFont(descriptor: $0, size: 4.2 * mm) } ?? f
            }()
            var x = 4 * mm, i = 0
            while i < strips.count {
                let day = strips[i].day
                var j = i
                while j < strips.count && strips[j].day == day { j += 1 }
                let frames = strips[i..<j].reduce(0) { $0 + $1.frames.count }
                // columns: wide enough that the day isn't a tall thin stack
                let dc = min(min(max(Int(ceil(sqrt(Double(frames) * 38 / 39 / 1.3))), 1), cols), j - i)
                labels.append((CGPoint(x: x, y: top), strips[i].dayName))
                var colY = [CGFloat](repeating: top + dayLabel * mm, count: dc)
                for st in strips[i..<j] {
                    var c = 0
                    for k in 1..<max(dc, 1) where colY[k] < colY[c] - 0.5 { c = k }
                    // laid down by hand: a little off its column, the gap above it never quite the same
                    let f0 = st.frames[0]
                    var hand = SeededRNG(seed: UInt64(bitPattern: Int64(f0.roll * 1009 + f0.frame * 31 + 7)))
                    let jx = (hand.f() - 0.5) * 2.4 * mm
                    let gap = (1.2 + hand.f() * hand.f() * 4.5) * mm
                    let len = (CGFloat(st.frames.count) * 38 + 4) * mm
                    rects.append(CGRect(x: x + CGFloat(c) * 39 * mm + jx, y: colY[c] + gap - 1.5 * mm, width: 35 * mm, height: len))
                    colY[c] += len + gap
                }
                // the next day to the right, past this one's columns (and its date written above them)
                let labelW = (strips[i].dayName.uppercased() as NSString).size(withAttributes: [.font: labelFont, .kern: 0.8 * mm]).width
                x += max(CGFloat(dc) * 39 * mm, labelW + 4 * mm) + 10 * mm
                i = j
            }
        }
        func strip(_ i: Int, _ n: Int) -> CGRect { rects[i] }
        func frame(_ s: CGRect, _ j: Int) -> CGRect {
            CGRect(x: s.minX + 5.5 * mm, y: s.minY + (2 + CGFloat(j) * 38 + 1) * mm, width: 24 * mm, height: 36 * mm)
        }
    }

    /// A strip of up to six frames, and the day it was shot.
    struct Strip { let frames: [PrintEntry]; let day: String; let dayName: String }

    private static let dayKey: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd"; return f }()
    private static let dayName: DateFormatter = { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("EEEEdMMMMyyyy"); return f }()

    /// The prints by day, oldest first; within a day by roll and frame, cut into strips of six.
    private var strips: [Strip] {
        let byDay = Dictionary(grouping: model.prints + [model.developing].compactMap { $0 }) { Self.dayKey.string(from: $0.taken) }
        return byDay.keys.sorted().flatMap { d -> [Strip] in
            let list = byDay[d]!
            let name = Self.dayName.string(from: list[0].taken)
            let byRoll = Dictionary(grouping: list, by: \.roll)
            return byRoll.keys.sorted().flatMap { r -> [Strip] in
                let frames = byRoll[r]!.sorted { $0.frame < $1.frame }
                return stride(from: 0, to: frames.count, by: 6).map { Strip(frames: Array(frames[$0..<min($0 + 6, frames.count)]), day: d, dayName: name) }
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let st = strips
            let layout = Layout(mm: geo.size.width / (4 * 35 + 5 * 4), top: 90, strips: st)
            let thumbsIn = thumbs.version                     // drawn again as thumbnails arrive
            ZStack(alignment: .top) {
                TimelineView(.animation(paused: !model.busy)) { tl in
                Canvas { ctx, size in
                    ctx.translateBy(x: pan.width, y: pan.height)
                    ctx.scaleBy(x: scale, y: scale)
                    let view = CGRect(x: -pan.width / scale, y: -pan.height / scale, width: size.width / scale, height: size.height / scale)
                    drawGlass(&ctx, view, size)
                    glassDust(&ctx, view)
                    // the day, in grease pencil on the glass above its strips
                    for (k, l) in layout.labels.enumerated() {
                        var g = ctx
                        g.translateBy(x: l.at.x, y: l.at.y + 14 * layout.mm * 0.55); g.rotate(by: .degrees(-0.6 + Double(k % 3) * 0.4))
                        g.draw(Text(l.text.uppercased()).font(.custom("Jost", size: 4.2 * layout.mm).weight(.bold)).kerning(0.8 * layout.mm)
                                .foregroundColor(Color(hex: 0x2E2A26, alpha: 0.8)), at: .zero, anchor: .leading)
                    }
                    _ = thumbsIn
                    for (i, s) in st.enumerated() {
                        // off the screen: not drawn, its thumbnails not asked for
                        if !layout.strip(i, s.frames.count).insetBy(dx: -6 * layout.mm, dy: -6 * layout.mm).intersects(view) { continue }
                        drawStrip(&ctx, layout, s.frames, i, now: tl.date)
                    }
                    if st.isEmpty {
                        ctx.draw(Text(Self.emptyText).font(.custom("Jost", size: 14)).foregroundColor(Color(hex: 0x55524C)),
                                 at: CGPoint(x: size.width / 2, y: size.height * 0.4))
                    }
                }
                }
                .layerEffect(ShaderLibrary.loupe(.float2(Float(geo.size.width), Float(geo.size.height)), .float(loupeT)),
                             maxSampleOffset: CGSize(width: 40, height: 40), isEnabled: loupeT > 0.001)
                .gesture(SimultaneousGesture(
                    MagnifyGesture().onChanged { g in
                        let ns = min(max(baseScale * g.magnification, 0.6), 8)
                        let c = g.startLocation
                        pan = CGSize(width: c.x - (c.x - basePan.width) * ns / baseScale, height: c.y - (c.y - basePan.height) * ns / baseScale)
                        scale = ns
                    }.onEnded { _ in baseScale = scale; basePan = pan; centred = true },
                    DragGesture().onChanged { g in pan = CGSize(width: basePan.width + g.translation.width, height: basePan.height + g.translation.height) }
                        .onEnded { _ in basePan = pan; centred = true }))
                .onTapGesture(count: 2) { location in
                    let ns: CGFloat = scale < 2 ? 3 : 1
                    pan = ns == 1 ? .zero : CGSize(width: location.x - (location.x - pan.width) * ns / scale, height: location.y - (location.y - pan.height) * ns / scale)
                    scale = ns; baseScale = ns; basePan = pan; centred = true
                }
                .gesture(SpatialTapGesture().onEnded { t in if let p = hit(t.location, layout, st) { viewing = p } })
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).sequenced(before: SpatialTapGesture(count: 1, coordinateSpace: .local)).onEnded { v in
                    if case .second(true, let tap?) = v, let p = hit(tap.location, layout, st) { model.toggleMark(p) }
                })

                // the table's edge: back; along the foot what's on the glass
                let ink = scale >= 3 ? Palette.cream : Color(hex: 0x3A3530)
                HStack(spacing: 10) {
                    // back: the arrow and the title one row to tap, a thumb's height (Android 0.1.12)
                    Button(action: done) {
                        HStack(spacing: 10) {
                            Text("‹").font(.custom("Jost", size: 30)).foregroundColor(ink)
                            Text("LIGHT TABLE").font(.custom("Jost", size: 16).weight(.bold)).kerning(2).foregroundColor(ink)
                        }
                        .frame(minHeight: 56).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Spacer()
                    Button { model.toggleDng() } label: {
                        Text("DNG " + (model.dngOut ? "ON" : "OFF")).font(.custom("Jost", size: 12).weight(.bold)).kerning(1)
                            .foregroundColor(model.dngOut ? Color(hex: 0x1E8A5C) : Color(hex: 0x7A746C))
                            .padding(.horizontal, 10).padding(.vertical, 5).background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.13)))
                    }.buttonStyle(.plain)
                    // the camera's own untouched RAW, into the gallery beside the print
                    Button { model.toggleRaw() } label: {
                        Text("RAW " + (model.rawOut ? "ON" : "OFF")).font(.custom("Jost", size: 12).weight(.bold)).kerning(1)
                            .foregroundColor(model.rawOut ? Color(hex: 0x1E8A5C) : Color(hex: 0x7A746C))
                            .padding(.horizontal, 10).padding(.vertical, 5).background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.13)))
                    }.buttonStyle(.plain)
                }
                .padding(.horizontal, 14).padding(.top, 12)
                VStack {
                    Spacer()
                    let days = Set(st.map(\.day)).count
                    let rolls = days == 0 ? "" : (days == 1 ? "1 day" : "\(days) days")
                    Text([rolls.isEmpty ? nil : rolls, "\(model.prints.count) frames",
                          scale >= 2 ? String(format: "loupe %.1fx", scale) : "pinch to look closer", "tap a frame to see it", "hold to mark it"]
                        .compactMap { $0 }.joined(separator: "  ·  "))
                        .font(.custom("Jost", size: 11)).foregroundColor(Palette.cream).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 8).background(Color(hex: 0x141312, alpha: 0.9))
                }
            }
            .background(Color(hex: 0xE9EAEE))
            // The table stays on the newest frame (Android 0.1.17): the one in the darkroom, else the
            // newest print (found in whichever strip it's in; else the last of the latest day). It
            // recentres when the strips or the newest frame change, unless the table was moved by
            // hand; a new newest frame clears that.
            .onAppear { recentre(st, layout, geo.size) }
            .onChange(of: "\(st.count)|\(newestID ?? "")|\(geo.size.width)x\(geo.size.height)") { _, _ in
                if newestID != lastNewest { lastNewest = newestID; centred = false }
                recentre(st, layout, geo.size)
            }
        }
        .ignoresSafeArea(edges: .bottom)
        // the table is the gallery: read it again on opening and whenever the app comes back
        .onAppear { model.loadPrints() }
        .onChange(of: scenePhase) { _, p in if p == .active { model.loadPrints() } }
        .overlay { if let p = viewing { PrintView(entry: p) { viewing = nil } } }
    }

    /// The newest frame: the one in the darkroom, else the newest print.
    private var newestID: String? { model.developing?.id ?? model.prints.max { $0.taken < $1.taken }?.id }

    /// The newest frame in the middle of the table, unless the table was moved by hand.
    private func recentre(_ st: [Strip], _ layout: Layout, _ size: CGSize) {
        guard !centred, !st.isEmpty else { return }
        var at: (Int, Int) = (st.count - 1, st[st.count - 1].frames.count - 1)
        if let id = newestID {
            for (i, s) in st.enumerated() { if let j = s.frames.firstIndex(where: { $0.id == id }) { at = (i, j) } }
        }
        let r = layout.frame(layout.strip(at.0, st[at.0].frames.count), at.1)
        pan = CGSize(width: size.width / 2 - r.midX * scale, height: size.height / 2 - r.midY * scale)
        basePan = pan
    }

    /// The loupe's strength: 0 at 2x, fully there by 3.5x.
    private var loupeT: Float {
        let t = Float(min(max((scale - 2) / 1.5, 0), 1)); return t * t * (3 - 2 * t)
    }

    private func hit(_ p: CGPoint, _ l: Layout, _ st: [Strip]) -> PrintEntry? {
        let q = CGPoint(x: (p.x - pan.width) / scale, y: (p.y - pan.height) / scale)
        for (i, s) in st.enumerated() {
            let r = l.strip(i, s.frames.count)
            for (j, e) in s.frames.enumerated() where e.id != "developing" && l.frame(r, j).insetBy(dx: -2 * l.mm, dy: -2 * l.mm).contains(q) { return e }
        }
        return nil
    }

    // MARK: drawing

    /// The light through the glass: tube banding and a soft mottle, mirrored as the table moves.
    private func drawGlass(_ ctx: inout GraphicsContext, _ view: CGRect, _ size: CGSize) {
        ctx.fill(Path(view), with: .color(Color(hex: 0xEDEDF0)))
        let band = size.height / 3.5
        var y = floor(view.minY / band) * band
        while y < view.maxY {
            ctx.fill(Path(CGRect(x: view.minX, y: y, width: view.width, height: band)),
                     with: .linearGradient(Gradient(colors: [.white.opacity(0.05), .black.opacity(0.035), .white.opacity(0.05)]),
                                           startPoint: CGPoint(x: 0, y: y), endPoint: CGPoint(x: 0, y: y + band)))
            y += band
        }
    }

    /// One speck of dust: a sprite centred on `p`, `size` across, turned.
    static func speck(_ ctx: inout GraphicsContext, _ sprite: CGImage, at p: CGPoint, size: CGFloat, turn: CGFloat, alpha: CGFloat) {
        var g = ctx
        g.opacity = alpha
        g.translateBy(x: p.x, y: p.y); g.rotate(by: .degrees(Double(turn)))
        g.draw(Image(decorative: sprite, scale: 1), in: CGRect(x: -size / 2, y: -size / 2, width: max(size, 0.5), height: max(size, 0.5)))
    }

    /// Dust, hairs and fine scratches on the glass itself, tile by tile from a fixed seed.
    private func glassDust(_ ctx: inout GraphicsContext, _ view: CGRect) {
        let tile: CGFloat = 320 / 2.625
        let x0 = Int(floor(view.minX / tile)), x1 = Int(floor(view.maxX / tile)), y0 = Int(floor(view.minY / tile)), y1 = Int(floor(view.maxY / tile))
        if (x1 - x0 + 1) * (y1 - y0 + 1) > 400 { return }
        for ty in y0...y1 { for tx in x0...x1 {
            var rng = SeededRNG(seed: UInt64(bitPattern: Int64(tx &* 73856093 ^ ty &* 19349663 ^ 2024)))
            let ox = CGFloat(tx) * tile, oy = CGFloat(ty) * tile
            for _ in 0..<10 {
                // a particle: one of the irregular specks, turned and sized at random
                let sprite = DustSprites.dark[Int(rng.f() * CGFloat(DustSprites.dark.count)) % DustSprites.dark.count]
                let d = (1.6 + 6.5 * rng.f() * rng.f()) / 2.625
                let c = CGPoint(x: ox + rng.f() * tile, y: oy + rng.f() * tile)
                Self.speck(&ctx, sprite, at: c, size: d, turn: rng.f() * 360, alpha: 0.25 + 0.6 * rng.f())
            }
            if rng.f() < 0.25 {                                   // a hair
                var p = CGPoint(x: ox + rng.f() * tile, y: oy + rng.f() * tile), a = rng.f() * 6.28
                var path = Path(); path.move(to: p)
                for _ in 0..<10 { a += (rng.f() - 0.5) * 0.7; p.x += cos(a) * 4 / 2.625; p.y += sin(a) * 4 / 2.625; path.addLine(to: p) }
                ctx.stroke(path, with: .color(Color(hex: 0x4D4D4D, alpha: 0.3)), lineWidth: 0.6 / 2.625)
            }
            if rng.f() < 0.12 {                                   // a long fine scratch
                let p = CGPoint(x: ox + rng.f() * tile, y: oy + rng.f() * tile), a = rng.f() * .pi, len = (120 + 500 * rng.f()) / 2.625
                var path = Path(); path.move(to: p); path.addLine(to: CGPoint(x: p.x + cos(a) * len, y: p.y + sin(a) * len))
                ctx.stroke(path, with: .color(rng.f() < 0.5 ? .white.opacity(0.12) : Color(hex: 0x646464, alpha: 0.12)), lineWidth: 1.5 / 2.625)
            }
        } }
    }

    /// The rect that fills `box` with the picture at its own aspect (centred, overflow cropped):
    /// a print whose shape isn't quite 2:3 is trimmed by the frame, never squeezed into it.
    static func cover(_ img: CGImage, _ box: CGSize, at c: CGPoint) -> CGRect {
        let s = max(box.width / CGFloat(img.width), box.height / CGFloat(img.height))
        let w = CGFloat(img.width) * s, h = CGFloat(img.height) * s
        return CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
    }

    /// One strip of film on the glass: punched base, rebate printing, the frames, dust, keepers.
    private func drawStrip(_ ctx: inout GraphicsContext, _ l: Layout, _ frames: [PrintEntry], _ index: Int, now: Date) {
        let r = l.strip(index, frames.count), mm = l.mm
        var rng = SeededRNG(seed: UInt64(bitPattern: Int64((frames.first?.frame ?? index) * 131 + (frames.first?.roll ?? 0) * 17 + 5)))
        var c = ctx
        // laid down by hand: never quite square
        c.translateBy(x: r.midX, y: r.midY); c.rotate(by: .degrees(Double((rng.f() - 0.5) * 1.6))); c.translateBy(x: -r.midX, y: -r.midY)
        // the base, punched: the light shows through the sprocket holes
        var film = Path(r)
        var y = r.minY + 1.2 * mm
        while y < r.maxY - 2 * mm {
            for x in [r.minX + 2.0 * mm, r.maxX - 4.79 * mm] { film.addRoundedRect(in: CGRect(x: x, y: y, width: 2.79 * mm, height: 1.98 * mm), cornerSize: CGSize(width: 0.5 * mm, height: 0.5 * mm)) }
            y += 4.75 * mm
        }
        c.fill(film, with: .color(Color(hex: 0x0D0D0D)), style: FillStyle(eoFill: true))
        // the rebate printing: exposed into the film at the factory, glowing out of the black
        let first = frames[0]
        let edge = first.bw ? Color(hex: 0xCCCCCC, alpha: 0.85) : Color(hex: 0xFFB34D, alpha: 0.85)
        let font = Font.system(size: 1.5 * mm, weight: .bold, design: .monospaced)
        var side = c
        side.clip(to: Path(r))                                // the stock name stays on its strip
        side.translateBy(x: r.minX + 0.5 * mm, y: r.minY + 3 * mm); side.rotate(by: .degrees(90))
        var x: CGFloat = 0
        while x < r.height - 10 * mm {
            side.draw(Text("\(first.stock.uppercased())  SAFETY FILM").font(font).kerning(0.2 * mm).foregroundColor(edge), at: CGPoint(x: x, y: 0), anchor: .bottomLeading)
            x += 115 * mm
        }
        for (j, e) in frames.enumerated() {
            let fr = l.frame(r, j)
            var n = c
            n.translateBy(x: r.maxX - 0.3 * mm, y: fr.minY); n.rotate(by: .degrees(90))
            n.draw(Text("\(e.frame)").font(font).foregroundColor(edge), at: CGPoint(x: 2 * mm, y: 0), anchor: .topLeading)
            n.draw(Text("▸ \(e.frame)A").font(font).foregroundColor(edge), at: CGPoint(x: fr.height / 2 + 1 * mm, y: 0), anchor: .topLeading)
        }
        // the frames: an upright print fills its frame, a landscape one lies on its side
        for (j, e) in frames.enumerated() {
            let fr = l.frame(r, j)
            if e.id == "developing", let st = model.devStart {
                // still in the darkroom: the timer counting down in the frame
                c.fill(Path(fr), with: .color(DarkroomTimer.frameBlack))
                var t = c
                DarkroomTimer.draw(&t, c: CGPoint(x: fr.midX, y: fr.midY), r: min(fr.width, fr.height) * 0.42,
                                   remaining: DarkroomTimer.remaining(start: st, set: model.devSet, now: now), set: model.devSet, now: now,
                                   pixelsPerPoint: displayScale * scale)    // sharp under the loupe
                continue
            }
            // the level of detail its size on the screen calls for (the cache sends a coarser one meanwhile)
            guard let img = e.thumb(ThumbLevel.forPixels(fr.height * scale * displayScale)) else {
                c.fill(Path(fr), with: .color(Color(hex: 0x1A1714)))           // its thumbnail on its way
                continue
            }
            var f = c
            f.clip(to: Path(fr))
            if img.width <= img.height {
                f.draw(Image(decorative: img, scale: 1), in: Self.cover(img, fr.size, at: CGPoint(x: fr.midX, y: fr.midY)))
            } else {
                f.translateBy(x: fr.midX, y: fr.midY); f.rotate(by: .degrees(90))
                f.draw(Image(decorative: img, scale: 1), in: Self.cover(img, CGSize(width: fr.height, height: fr.width), at: .zero))
            }
        }
        // dust printed in with the pictures; now and then a hair
        for _ in 0..<(2 + Int(rng.f() * 3) + frames.count * 2) {
            let p = CGPoint(x: r.minX + rng.f() * r.width, y: r.minY + rng.f() * r.height)
            let d = (0.25 + 0.7 * rng.f() * rng.f()) * mm
            let sprite = DustSprites.white[Int(rng.f() * CGFloat(DustSprites.white.count)) % DustSprites.white.count]
            Self.speck(&c, sprite, at: p, size: d, turn: rng.f() * 360, alpha: 0.8)
        }
        if rng.f() < 0.4 {
            var p = CGPoint(x: r.minX + rng.f() * r.width, y: r.minY + rng.f() * r.height), a = rng.f() * 6.28
            var hair = Path(); hair.move(to: p)
            for _ in 0..<8 { a += (rng.f() - 0.5) * 0.8; p.x += cos(a) * 0.8 * mm; p.y += sin(a) * 0.8 * mm; hair.addLine(to: p) }
            c.stroke(hair, with: .color(Color(hex: 0xE6E6E6, alpha: 0.55)), lineWidth: 0.07 * mm)
        }
        // keepers: ringed in red china marker, wobbly, gone over twice
        for (j, e) in frames.enumerated() where model.marked.contains(e.id) { greasePencil(&c, l.frame(r, j), e.roll * 100 + e.frame, mm) }
    }

    private func greasePencil(_ ctx: inout GraphicsContext, _ fr: CGRect, _ seed: Int, _ mm: CGFloat) {
        var rng = SeededRNG(seed: UInt64(seed * 7919 + 3))
        let box = fr.insetBy(dx: -1.6 * mm, dy: -1.6 * mm)
        func j() -> CGFloat { (rng.f() - 0.5) * 2.4 * mm }
        for pass in 0...1 {
            let cs = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)]
            let start = CGPoint(x: cs[0].x + j(), y: cs[0].y + j())
            var path = Path(); path.move(to: start)
            for k in 1...4 {
                let a = cs[(k - 1) % 4], b = cs[k % 4]
                let mid = CGPoint(x: (a.x + b.x) / 2 + j() * 0.6, y: (a.y + b.y) / 2 + j() * 0.6)
                let end = k == 4 ? CGPoint(x: start.x + 2 * mm, y: start.y + j() * 0.4) : CGPoint(x: b.x + j(), y: b.y + j())
                path.addQuadCurve(to: end, control: mid)
            }
            ctx.stroke(path, with: .color(Color(hex: 0xCC1412, alpha: pass == 0 ? 0.72 : 0.5)),
                       style: StrokeStyle(lineWidth: (pass == 0 ? 0.9 : 0.6) * mm, lineCap: .round, lineJoin: .round))
        }
    }
}

/// A small seeded random generator (the table's dust and hairs stay put).
struct SeededRNG {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func f() -> CGFloat { CGFloat(next() >> 11) / CGFloat(1 << 53) }
}

/// A print full view: the print, its label, Share (and its DNG). The before/after view went
/// with Android 0.1.9: once a print is made the app keeps no copy of the camera's picture.
struct PrintView: View {
    let entry: PrintEntry
    let close: () -> Void
    /// The files to share: the app's own while it holds the print, else exported from Photos.
    @State private var files: (jpg: URL?, dng: URL?) = (nil, nil)
    @State private var sheet = false
    /// The print at the screen's size, once read; the medium thumbnail meanwhile.
    @State private var big: CGImage?
    @ObservedObject private var thumbs = ThumbTick.shared

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea().onTapGesture(perform: close)
            VStack(spacing: 10) {
                if let img = big ?? entry.thumb(.medium) {
                    Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fit)
                } else { Color(hex: 0x1A1714).aspectRatio(2 / 3, contentMode: .fit) }
                Text(entry.label).font(.custom("Jost", size: 12)).foregroundColor(Palette.dim).multilineTextAlignment(.center)
                HStack(spacing: 24) {
                    Button { sheet = true } label: { Text("SHARE").font(.custom("Jost", size: 12).weight(.bold)).kerning(2).foregroundColor(Palette.amber) }.buttonStyle(.plain)
                    Button(action: close) { Text("CLOSE").font(.custom("Jost", size: 12).weight(.bold)).kerning(2).foregroundColor(Palette.dim) }.buttonStyle(.plain)
                }
                .frame(minHeight: 44)
            }
            .padding()
            if sheet {
                Color.black.opacity(0.35).ignoresSafeArea().onTapGesture { sheet = false }
                VStack { Spacer(); ShareSheet(jpg: files.jpg, dng: files.dng) { sheet = false } }.padding(12)
            }
        }
        .task {
            // the print itself, at the screen's size (2400 px: a phone's long side and then some)
            if FileManager.default.fileExists(atPath: entry.url.path) {
                let u = entry.url
                big = await Task.detached {
                    CGImageSourceCreateWithURL(u as CFURL, nil).flatMap {
                        CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                    kCGImageSourceThumbnailMaxPixelSize: 2400] as CFDictionary)
                    }
                }.value
            } else {
                #if !targetEnvironment(macCatalyst)
                if let id = entry.assetID { big = await Gallery.image(id, px: 2400) }
                #endif
            }
        }
        .task {
            let fm = FileManager.default
            if fm.fileExists(atPath: entry.url.path) {
                let dng = entry.url.deletingPathExtension().appendingPathExtension("dng")
                files = (entry.url, fm.fileExists(atPath: dng.path) ? dng : nil)
            } else {
                #if !targetEnvironment(macCatalyst)
                if let id = entry.assetID { files = await Gallery.export(id) }
                #endif
            }
        }
    }
}

/// What to do with a print (Android ShareSheet): share it or open it in another app, the same
/// for its DNG (the print in high dynamic range, for a raw editor).
struct ShareSheet: View {
    let jpg: URL?
    let dng: URL?
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            item("Share the print", "Instagram, Photos, a message…", jpg) { OpenIn.share($0) }
            item("Open the print in…", "an editor or viewer", jpg) { OpenIn.open($0) }
            item("Share the DNG", dng != nil ? "the print in high dynamic range, for a raw editor" : "no DNG for this frame (the light table's DNG switch was off)", dng) { OpenIn.share($0) }
            item("Open the DNG in…", "Lightroom, Darkroom, Photomator…", dng) { OpenIn.open($0) }
            Button(action: done) { Text("Cancel").font(.custom("Jost", size: 14).weight(.semibold)).foregroundColor(Palette.dim)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 12).contentShape(Rectangle()) }.buttonStyle(.plain)
        }
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(hex: 0x141312, alpha: 0.94)))
    }

    private func item(_ label: String, _ sub: String, _ url: URL?, _ act: @escaping (URL) -> Void) -> some View {
        Button { if let u = url { done(); act(u) } } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.custom("Jost", size: 14).weight(.semibold)).foregroundColor(url != nil ? Palette.cream : Palette.dim)
                Text(sub).font(.custom("Jost", size: 10)).foregroundColor(Palette.dim)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 10).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(url == nil)
    }
}

/// Hands a file to another app: the system's share sheet, or its Open In menu.
@MainActor
enum OpenIn {
    private static var keep: UIDocumentInteractionController?
    private static var top: UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var vc = scene?.windows.first { $0.isKeyWindow }?.rootViewController
        while let p = vc?.presentedViewController { vc = p }
        return vc
    }
    static func share(_ url: URL) {
        guard let vc = top else { return }
        let a = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        a.popoverPresentationController?.sourceView = vc.view
        a.popoverPresentationController?.sourceRect = CGRect(x: vc.view.bounds.midX, y: vc.view.bounds.maxY - 40, width: 1, height: 1)
        vc.present(a, animated: true)
    }
    static func open(_ url: URL) {
        guard let vc = top else { return }
        let d = UIDocumentInteractionController(url: url)
        keep = d
        if !d.presentOpenInMenu(from: CGRect(x: vc.view.bounds.midX, y: vc.view.bounds.maxY - 40, width: 1, height: 1), in: vc.view, animated: true) {
            share(url)          // no app takes it: the share sheet instead
        }
    }
}
