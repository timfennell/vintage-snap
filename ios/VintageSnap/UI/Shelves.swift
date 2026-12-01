import ImageIO
import SwiftUI

/// A panel over the body: a title, a subtitle and a back arrow (Android ui/Screens.kt Panel).
struct Panel<Content: View>: View {
    let title: String
    let subtitle: String
    let back: () -> Void
    /// false: the content lays itself out (the film shelf scrolls its list and pins its foot)
    var scrolls = true
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // back: the arrow and the title one row to tap, a thumb's height (Android 0.1.12)
            Button(action: back) {
                HStack(spacing: 10) {
                    Text("‹").font(.custom("Jost", size: 30)).foregroundColor(Palette.cream)
                    Text(title).font(.custom("Jost", size: 20).weight(.semibold)).kerning(3).foregroundColor(Palette.cream)
                    Spacer()
                }
                .frame(minHeight: 56).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Text(subtitle).font(.custom("Jost", size: 12)).foregroundColor(Palette.dim).padding(.bottom, 10)
            if scrolls { ScrollView { VStack(alignment: .leading, spacing: 4) { content } } }
            else { VStack(alignment: .leading, spacing: 4) { content }.frame(maxHeight: .infinity, alignment: .top).padding(.bottom, 8) }
        }
        .padding(.horizontal, 18).padding(.top, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.leather.ignoresSafeArea())
    }
}

/// The camera bag (Android ui/Screens.kt LensBagScreen, 0.1.5): a shelf per lens collection,
/// then Filters and Film, the tabs scrolling so the open shelf's shows. Only the lenses this
/// phone's cameras can frame, each with what it leaves.
struct BagSheet: View {
    @ObservedObject var model: BodyModel
    var startShelf: String? = nil
    let done: () -> Void
    @State private var shelf = 0

    private var names: [String] {
        #if targetEnvironment(macCatalyst)
        lensCollections.map(\.name) + ["Filters", "Film"]
        #else
        lensCollections.map(\.name) + ["Filters", "Film", "Focus"]
        #endif
    }
    private var filtersShelf: Int { lensCollections.count }
    private var filmShelf: Int { lensCollections.count + 1 }
    private var focusShelf: Int { lensCollections.count + 2 }

    var body: some View {
        Panel(title: "CAMERA BAG", subtitle: subtitle, back: done, scrolls: shelf != filmShelf) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(names.enumerated()), id: \.offset) { i, n in
                            Button { shelf = i; Feel.shared.tick() } label: {
                                Text(n).font(.custom("Jost", size: 12)).foregroundColor(i == shelf ? Palette.leather : Palette.cream)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(i == shelf ? Palette.amber : Palette.panel))
                            }.buttonStyle(.plain).id(i)
                        }
                    }
                }
                .onAppear { proxy.scrollTo(shelf, anchor: .center) }
                .onChange(of: shelf) { _, v in withAnimation { proxy.scrollTo(v, anchor: .center) } }
            }
            .padding(.bottom, 8)
            if shelf == filtersShelf {
                ForEach(Array(lensFilters.enumerated()), id: \.offset) { i, f in
                    row(f.name, f.about, selected: i == model.filterIndex) { model.setFilter(i); done() }
                }
            } else if shelf == filmShelf {
                FilmShelf(model: model, loaded: done)
            } else if shelf == focusShelf {
                #if !targetEnvironment(macCatalyst)
                FocusShelf(model: model, started: done)
                #endif
            } else {
                ForEach(lensCollections[shelf].lenses.filter { model.framing(of: $0) != nil }, id: \.name) { l in
                    let fr = model.framing(of: l)!
                    let i = model.bag.firstIndex { $0.name == l.name } ?? 0
                    lensRow(l, fr, selected: i == model.lensIndex) { model.mount(i); done() }
                }
            }
        }
        .onAppear {
            let mounted = Flare.collection(model.lens)
            shelf = startShelf.flatMap { names.firstIndex(of: $0) } ?? lensCollections.firstIndex { $0.name == mounted } ?? 0
        }
    }

    private var subtitle: String {
        if shelf == filtersShelf { return "screw-in and drop-in filters: colour for b&w and colour film, ND, effects" }
        if shelf == filmShelf { return "film: loading a roll rewinds the one in the camera (frame \(model.framesShot) of \(model.stock.exposures))" }
        if shelf == focusShelf { return "focus: teach each camera's lens its distances, so the focus ring, the prism and the prints agree with the tape measure" }
        return lensCollections[min(shelf, lensCollections.count - 1)].about
    }

    /// The name on its line, the specs on the next (a long note can't crush the name), the description.
    private func lensRow(_ l: Lens, _ fr: Framing, selected: Bool, _ action: @escaping () -> Void) -> some View {
        let iris = l.isPinhole ? "pinhole \(l.pinholeMM) mm" : (l.blades >= 3 ? "\(l.blades)-blade iris" : "round iris")
        let move = l.tiltRange.map { " · tilt \(Int($0))°" } ?? l.shiftRange.map { " · shift \(Int($0)) mm" } ?? ""
        let specs = "\(iris) · close \(Int(l.minFocusM * 100)) cm\(move) · \(fr.cameraRole) " + fr.mpLabel
            + (fr.isWider(than: l) ? String(format: " · at the %@'s %.0f mm view", fr.cameraRole, fr.camera.f36) : "")
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text((selected ? "▶ " : "") + l.name).font(.custom("Jost", size: 14).weight(.semibold)).foregroundColor(selected ? Palette.amber : Palette.cream)
                Text(specs).font(.custom("Jost", size: 11)).foregroundColor(Palette.amber.opacity(0.75))
                Text(l.inspiredBy).font(.custom("Jost", size: 11)).foregroundColor(Palette.dim)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8).padding(.horizontal, 12)
            .background(selected ? Palette.amber.opacity(0.2) : Palette.panel)
        }
        .buttonStyle(.plain)
    }

    private func row(_ title: String, _ sub: String, selected: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text((selected ? "▶ " : "") + title).font(.custom("Jost", size: 14).weight(.semibold)).foregroundColor(selected ? Palette.amber : Palette.cream)
                Text(sub).font(.custom("Jost", size: 11)).foregroundColor(Palette.dim).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8).padding(.horizontal, 12)
            .background(selected ? Palette.amber.opacity(0.2) : Palette.panel)
        }
        .buttonStyle(.plain)
    }
}

/// The film stocks, the rating (push / pull, -1 to +3) and LOAD (Android FilmShelf): on its own
/// screen, and as the camera bag's Film shelf.
struct FilmShelf: View {
    @ObservedObject var model: BodyModel
    @ObservedObject private var thumbs = ThumbTick.shared
    let loaded: () -> Void
    @State private var choice = 0
    @State private var push = 0
    @State private var loupe: PrintEntry?

    // As on Android: the stocks scroll in the space above; the chosen one's sample, its rating
    // (push / pull) and LOAD stay pinned at the foot, always in view.
    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
            ScrollView {
            VStack(spacing: 0) {
            ForEach(Array(filmStocks.enumerated()), id: \.offset) { i, s in
                VStack(spacing: 0) {
                    Button { if choice != i { choice = i; push = 0; Feel.shared.tick() } } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text((i == choice ? "▶ " : "") + s.name).font(.custom("Jost", size: 14).weight(.semibold))
                                    .foregroundColor(i == choice ? Palette.amber : Palette.cream)
                                Text(s.inspiredBy).font(.custom("Jost", size: 11)).foregroundColor(Palette.dim).lineLimit(1)
                            }
                            Spacer()
                            Text("ISO \(Int(s.iso)) · \(s.blackAndWhite ? "B&W" : (s.falseColourIR ? "IR" : "colour")) · \(s.exposures) exp")
                                .font(.custom("Jost", size: 11)).foregroundColor(Palette.dim)
                        }
                        .padding(.vertical, 8).padding(.horizontal, 12)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                .background(i == choice ? Palette.amber.opacity(0.2) : Palette.panel)
                .id(i)
            }
            }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .onAppear { proxy.scrollTo(model.stockIndex, anchor: .center) }
            }
            rating(filmStocks[choice]).padding(.top, 10)
        }
        .onAppear { choice = model.stockIndex; push = model.push; model.loadPrints() }
        .fullScreenCover(item: $loupe) { e in FilmLoupe(entry: e) { loupe = nil } }
    }

    /// A print on this film to show beside it (Android 0.1.20): the newest at the chosen rating, else
    /// the newest on it at any rating.
    private func sample(_ s: FilmStock) -> (entry: PrintEntry, exact: Bool)? {
        let on = model.prints.filter { $0.stock == s.name }.sorted { $0.taken > $1.taken }
        if let e = on.first(where: { ($0.push ?? 0) == push }) { return (e, true) }
        return on.first.map { ($0, false) }
    }
    private func ratingWords(_ p: Int) -> String { p == 0 ? "at box speed" : (p > 0 ? "pushed +\(p)" : "pulled \(p)") }

    @ViewBuilder private func rating(_ s: FilmStock) -> some View {
        VStack(spacing: 6) {
            // a print on it: the chosen film beside a sample of it; tap it for the loupe
            HStack(alignment: .top, spacing: 10) {
                if let sm = sample(s), let pic = sm.entry.thumb(.small) {
                    Image(decorative: pic, scale: 1).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: 84, height: 116).clipped()
                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.black.opacity(0.6), lineWidth: 1))
                        .onTapGesture { loupe = sm.entry }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.inspiredBy).font(.custom("Jost", size: 11)).foregroundColor(Palette.cream).fixedSize(horizontal: false, vertical: true)
                        Text("a print " + ratingWords(sm.entry.push ?? 0) + (sm.exact ? "" : " (none yet " + ratingWords(push) + ")"))
                            .font(.custom("Jost", size: 10)).foregroundColor(Palette.dim)
                        Text("tap to look closer").font(.custom("Jost", size: 10)).foregroundColor(Palette.dim)
                    }
                } else {
                    Text("no prints on this film yet").font(.custom("Jost", size: 11)).foregroundColor(Palette.dim)
                }
                Spacer(minLength: 0)
            }
            HStack {
                Button { if push > -1 { push -= 1; Feel.shared.click() } } label: {
                    Text("◀").font(.system(size: 22)).foregroundColor(push > -1 ? Palette.amber : Palette.dim).padding(.horizontal, 14).padding(.vertical, 6)
                }.buttonStyle(.plain)
                Spacer()
                VStack(spacing: 0) {
                    Text("RATE AT EI \(Int(s.iso * pow(2, Float(push))))").font(.custom("Jost", size: 15).weight(.semibold)).foregroundColor(Palette.amber)
                    Text(push == 0 ? "box speed" : (push > 0 ? "push +\(push) · develop longer" : "pull \(push) · develop shorter"))
                        .font(.custom("Jost", size: 11)).foregroundColor(Palette.dim)
                }
                Spacer()
                Button { if push < 3 { push += 1; Feel.shared.click() } } label: {
                    Text("▶").font(.system(size: 22)).foregroundColor(push < 3 ? Palette.amber : Palette.dim).padding(.horizontal, 14).padding(.vertical, 6)
                }.buttonStyle(.plain)
            }
            Button { model.load(stock: choice, push: push); loaded() } label: {
                Text("LOAD \(s.name.uppercased())").font(.custom("Jost", size: 14).weight(.bold)).foregroundColor(Palette.leather)
                    .frame(maxWidth: .infinity).padding(12).background(RoundedRectangle(cornerRadius: 6).fill(Palette.amber))
            }.buttonStyle(.plain)
        }
    }
}

/// Loading film from the camera's stock name or frame counter: the same shelf on its own.
struct FilmSheet: View {
    @ObservedObject var model: BodyModel
    let done: () -> Void
    var body: some View {
        Panel(title: "LOAD FILM", subtitle: "the roll in the camera (frame \(model.framesShot) of \(model.stock.exposures)) is rewound and put away", back: done, scrolls: false) {
            FilmShelf(model: model, loaded: done)
        }
    }
}

#if !targetEnvironment(macCatalyst)
/// The bag's Focus shelf (Android's focus calibration): each phone camera that can focus, its
/// calibration's state, and CALIBRATE / REDO, which starts the guided steps under the finder.
struct FocusShelf: View {
    @ObservedObject var model: BodyModel
    let started: () -> Void
    var body: some View {
        // ML upres (Android 0.1.26): after the burst is stacked, a neural enlarger (Real-ESRGAN)
        // makes the print 2x or 4x the camera's crop, before the lens and the film are put on it
        VStack(alignment: .leading, spacing: 4) {
            Text("ML UPRES").font(.custom("Jost", size: 13).weight(.bold)).kerning(1).foregroundColor(Palette.cream)
            Text(String(format: "After the burst is stacked, a neural enlarger makes the print 2x or 4x the camera's crop (up to %.0f px), before the lens and film go on. Slower to develop.", Developer.upresPrintMax))
                .font(.custom("Jost", size: 11)).foregroundColor(Palette.dim).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ForEach([(0, "OFF"), (2, "2×"), (4, "4×")], id: \.0) { f, label in
                    let on = model.mlUpres == f
                    Button { model.setUpres(f); Feel.shared.click() } label: {
                        Text(label).font(.custom("Jost", size: 13).weight(.bold)).foregroundColor(on ? Palette.leather : Palette.cream)
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 4).fill(on ? Palette.amber : Palette.leather))
                    }.buttonStyle(.plain)
                }
                Spacer().frame(width: 4)
                if model.mlUpres > 0 {
                    Text(UpresML.available ? "model ready" : "the model isn't in this build")
                        .font(.custom("Jost", size: 11)).foregroundColor(UpresML.available ? Palette.amber : Palette.led)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).background(RoundedRectangle(cornerRadius: 6).fill(Palette.panel))
        ForEach(model.rig.cameras, id: \.id) { cam in
            let focusable = model.rig.focusable(cam.id)
            let cal = FocusCalibration.load(cam.id)
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(cam.name + String(format: " · %.0f mm", cam.f36)).font(.custom("Jost", size: 14).weight(.semibold)).foregroundColor(Palette.cream)
                    Text(focusable ? cal.status : "fixed focus: nothing to calibrate").font(.custom("Jost", size: 11)).foregroundColor(Palette.dim)
                }
                Spacer()
                if focusable {
                    Button { model.startCalibration(cam); started() } label: {
                        Text(cal.infinity == nil ? "CALIBRATE" : "REDO").font(.custom("Jost", size: 12).weight(.bold)).kerning(1).foregroundColor(Palette.leather)
                            .padding(.horizontal, 12).padding(.vertical, 7).background(RoundedRectangle(cornerRadius: 5).fill(Palette.amber))
                    }.buttonStyle(.plain)
                }
            }
            .padding(.vertical, 8).padding(.horizontal, 12).background(Palette.panel)
        }
        CreditsCard()
    }
}

/// Who made what the app is built from (Android 0.1.31 CREDITS card, adapted to what iOS uses:
/// Apple's frameworks in place of ONNX Runtime and ARCore). Each entry opens its page.
struct CreditsCard: View {
    @Environment(\.openURL) private var openURL
    private static let entries: [(String, String, String)] = [
        ("Vintage Click", "GPL-3.0 · the lenses, film stocks, filters, sounds, lens and film shaders, and the icon", "https://github.com/timfennell/vintage-click"),
        ("Depth Anything V2 Small", "Apache-2.0 · relative depth for every print and the live finder", "https://github.com/DepthAnything/Depth-Anything-V2"),
        ("Metric3D v2 ViT-S", "BSD-2-Clause · the depth's scale in metres", "https://github.com/YvanYin/Metric3D"),
        ("Real-ESRGAN", "BSD-3-Clause · realesr-general-x4v3, the ML upres enlarger", "https://github.com/xinntao/Real-ESRGAN"),
        ("Core ML, ARKit, Metal", "Apple's frameworks, part of iOS · run the models, track parallax capture (and its LiDAR depth), draw the finder", "https://developer.apple.com/documentation"),
        ("Jost", "SIL Open Font License · by indestructible type*, in place of Futura", "https://github.com/indestructible-type/Jost"),
    ]
    private static let source = "https://github.com/timfennell/vintage-snap"

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("CREDITS").font(.custom("Jost", size: 13).weight(.bold)).kerning(1).foregroundColor(Palette.cream)
            Text("Vintage Snap \(ShotRecord.appVersion) · an \(CameraModel.ohiKorS3.fullName) · free software under GPL-3.0. Lens, film and camera makers' names are fictional.")
                .font(.custom("Jost", size: 11)).foregroundColor(Palette.dim).fixedSize(horizontal: false, vertical: true)
            Text("Relensed images are computational photographs and may be flagged by AI detectors")
                .font(.custom("Jost", size: 11)).foregroundColor(Palette.cream).fixedSize(horizontal: false, vertical: true)
            ForEach(Self.entries, id: \.0) { name, what, url in
                Button { if let u = URL(string: url) { openURL(u) } } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name).font(.custom("Jost", size: 13).weight(.semibold)).foregroundColor(Palette.amber)
                        Text(what).font(.custom("Jost", size: 11)).foregroundColor(Palette.dim).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Button { if let u = URL(string: Self.source) { openURL(u) } } label: {
                Text("Source code: github.com/timfennell/vintage-snap").font(.custom("Jost", size: 11)).foregroundColor(Palette.amber)
                    .padding(.vertical, 6).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).background(RoundedRectangle(cornerRadius: 6).fill(Palette.panel))
    }
}

/// The calibration's steps, under the finder: infinity, then two tape-measured targets.
struct CalibrationBanner: View {
    @ObservedObject var model: BodyModel
    var body: some View {
        if let run = model.calibration {
            VStack(alignment: .leading, spacing: 6) {
                Text("FOCUS · \(run.camera.name.uppercased()) · STEP \(min(run.step + 1, 3)) OF 3").font(.custom("Jost", size: 11).weight(.bold)).kerning(1.5).foregroundColor(Palette.amber)
                Text(instruction(run)).font(.custom("Jost", size: 12)).foregroundColor(Palette.cream).fixedSize(horizontal: false, vertical: true)
                if let n = run.note { Text(n).font(.custom("Jost", size: 11)).foregroundColor(Palette.led) }
                HStack(spacing: 8) {
                    if run.step > 0 && run.step < 3 {
                        TextField(String(format: "%.1f", run.suggested[run.step - 1]), text: $model.calibrationMetres)
                            .keyboardType(.decimalPad).font(.custom("Jost", size: 14)).foregroundColor(Palette.cream)
                            .padding(.horizontal, 8).padding(.vertical, 6).frame(width: 80)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.35)))
                        Text("m").font(.custom("Jost", size: 12)).foregroundColor(Palette.dim)
                    }
                    Spacer()
                    if run.step < 3 {
                        Button { model.calibrationSet() } label: { pill(run.busy ? "…" : "SET", filled: true) }.buttonStyle(.plain).disabled(run.busy)
                    }
                    Button { model.endCalibration() } label: { pill(run.step >= 3 ? "DONE" : "CANCEL", filled: run.step >= 3) }.buttonStyle(.plain)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 6).fill(Palette.panel))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.amber.opacity(0.5), lineWidth: 1))
        }
    }

    private func instruction(_ r: BodyModel.CalibrationRun) -> String {
        switch r.step {
        case 0: return "Point the camera at something far away (past 20 m: a building, a tree across the street), tap it in the finder, hold still, then SET."
        case 1, 2: return String(format: "Put a target about %.1f m away and measure the distance to the phone with a tape. Tap the target in the finder, type the distance, then SET.", r.suggested[r.step - 1])
        default: return "Done: the focus ring, the split prism and the prints now use this camera's own lens."
        }
    }
    private func pill(_ t: String, filled: Bool) -> some View {
        Text(t).font(.custom("Jost", size: 12).weight(.bold)).kerning(1).foregroundColor(filled ? Palette.leather : Palette.cream)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 5).fill(filled ? Palette.amber : Color.black.opacity(0.3)))
    }
}
#endif

/// A film shelf sample under the loupe (Android 0.1.20 FilmLoupe): the print at full resolution,
/// from 3x, pinch 1x to 8x, drag to pan, tap to close; the light table's loupe glass over it.
struct FilmLoupe: View {
    let entry: PrintEntry
    let close: () -> Void
    @ObservedObject private var thumbs = ThumbTick.shared
    @State private var image: CGImage?
    @State private var scale: CGFloat = 3
    @State private var base: CGFloat = 3
    @State private var pan: CGSize = .zero
    @State private var basePan: CGSize = .zero

    var body: some View {
        GeometryReader { g in
            if let img = image ?? entry.thumb(.medium) {
            let fit = min(g.size.width / CGFloat(img.width), g.size.height / CGFloat(img.height))
            let t = Float(min(max((scale - 2) / 1.5, 0), 1))
            ZStack {
                Color(hex: 0xE9EAEE)
                Image(decorative: img, scale: 1).resizable()
                    .frame(width: CGFloat(img.width) * fit, height: CGFloat(img.height) * fit)
                    .scaleEffect(scale).offset(pan)
            }
            .frame(width: g.size.width, height: g.size.height)
            .compositingGroup()
            .layerEffect(ShaderLibrary.loupe(.float2(Float(g.size.width), Float(g.size.height)), .float(t * t * (3 - 2 * t))),
                         maxSampleOffset: CGSize(width: 40, height: 40), isEnabled: scale > 2.01)
            .contentShape(Rectangle())
            .gesture(SimultaneousGesture(
                MagnifyGesture().onChanged { v in scale = min(max(base * v.magnification, 1), 8) }.onEnded { _ in base = scale },
                DragGesture(minimumDistance: 4).onChanged { v in pan = CGSize(width: basePan.width + v.translation.width, height: basePan.height + v.translation.height) }
                    .onEnded { _ in basePan = pan }))
            .onTapGesture(perform: close)
            } else { Color(hex: 0xE9EAEE).onTapGesture(perform: close) }
        }
        .ignoresSafeArea()
        .task {
            // the print at full resolution: the app's own copy, else the one in Photos
            var url: URL? = FileManager.default.fileExists(atPath: entry.url.path) ? entry.url : nil
            #if !targetEnvironment(macCatalyst)
            if url == nil, let id = entry.assetID { url = await Gallery.export(id).jpg }
            #endif
            if let u = url, let src = CGImageSourceCreateWithURL(u as CFURL, nil) { image = CGImageSourceCreateImageAtIndex(src, 0, nil) }
        }
    }
}
