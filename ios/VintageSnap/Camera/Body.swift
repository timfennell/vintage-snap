import Combine
import Metal
#if canImport(UIKit)
import UIKit
#endif
import SwiftUI
import UniformTypeIdentifiers
import ImageIO

/// A print on the light table.
struct PrintEntry: Identifiable {
    var id: String { url.lastPathComponent }
    var roll: Int
    let frame: Int
    let label: String
    /// The picture held in hand (a print developed this session, at the medium thumbnail's size);
    /// prints read back from the gallery have none: theirs come from the thumbnail cache (`thumb`).
    var own: CGImage? = nil
    let url: URL
    var stock = ""
    var bw = false
    /// The camera's own picture it was developed from (BEFORE / AFTER), and the lens's crop of it.
    var source: URL?
    var crop: Float = 0
    /// When it was taken (the light table lays the strips out by day).
    var taken = Date()
    /// The gallery's copy (a Photos asset), once the print is there: `url` then names it only.
    var assetID: String? = nil
    /// The roll's rating when it was shot (nil: printed before it was noted).
    var push: Int? = nil
    /// Its thumbnails' key while it's a file in the app (not yet, or never, in Photos).
    var fileKey: String? = nil
}

/// The deck's depth slide (see BodyModel.depthMode): OFF, LIDR, PRLX.
enum DepthMode: String { case off, lidar, parallax }

/// What the light table needs to know about a print, saved beside it (VINTAGESNAP_….json).
struct PrintInfo: Codable { var roll: Int; var frame: Int; var label: String; var stock: String; var bw: Bool; var source: String?; var crop: Float?; var focusM: Float? = nil; var lensPosition: Float? = nil }

/// The camera body's state (Android ui/Body.kt): the mounted lens and its rings, the roll,
/// the frames shot, the prints. Settings persist between launches.
@MainActor
final class BodyModel: ObservableObject {
    let bag: [Lens] = lensCollections.flatMap(\.lenses)
    private let prefs = UserDefaults.standard

    @Published private(set) var lensIndex: Int
    /// The aperture ring, in stops of the lens's own scale (fractional while turning).
    @Published var aperturePos: Float { didSet { prefs.set(aperturePos, forKey: "aperture") } }
    /// The focus ring, in marks of the lens's scale; NaN = follow the tapped subject (AF).
    @Published var focusPos: Float { didSet { prefs.set(focusPos, forKey: "focus"); driveLens() } }
    /// The shutter dial: index into shutterSpeeds (fractional while turning).
    @Published var shutterPos: Float { didSet { prefs.set(shutterPos, forKey: "shutter") } }
    @Published private(set) var stockIndex: Int
    @Published private(set) var push: Int
    @Published private(set) var filterIndex: Int
    @Published private(set) var framesShot: Int
    /// What the frame counter shows: it turns when the advance lever is heard, not at capture.
    @Published private(set) var counterShows: Int
    @Published private(set) var roll: Int
    /// A tilt lens's rock (degrees, across and up) and a shift lens's shift (mm), as set in the finder.
    @Published var tiltX: Float = 0
    @Published var tiltY: Float = 0
    @Published var shiftX: Float = 0
    @Published var shiftY: Float = 0
    /// The focus point in the finder (fractions).
    @Published var focusX: Float = 0.5
    @Published var focusY: Float = 0.5
    @Published private(set) var busy = false { didSet { liveDepth?.paused = busy } }
    /// The darkroom timer (Android 0.1.10): when the frame in development began and what the timer
    /// was wound to, the expected time (a running average of the last developments, 5 to 300 s).
    @Published private(set) var devStart: Date?
    @Published private(set) var devSet: Float = 40
    private var devEstimate: Float {
        get { (UserDefaults.standard.object(forKey: "devEstimate") as? Float) ?? 40 }
        set { UserDefaults.standard.set(min(max(newValue, 5), 300), forKey: "devEstimate") }
    }
    /// ML upres after stacking (Android 0.1.26): 0 off, 2 or 4 (the print that much larger than the camera's crop).
    @Published private(set) var mlUpres: Int = UserDefaults.standard.integer(forKey: "mlUpres")
    func setUpres(_ f: Int) { mlUpres = f; UserDefaults.standard.set(f, forKey: "mlUpres") }
    /// What a development uses: the setting, when the model is there.
    var upresInUse: Int { UpresML.available ? (ProcessInfo.processInfo.environment["VS_UPRES"].flatMap(Int.init) ?? mlUpres) : 0 }
    /// The darkroom timer's setting by kind of development, each learnt from its own frames
    /// (Android 0.1.26): plain, super-resolution (a long lens's burst), and either with ML upres at 2x or 4x.
    private func devKey(superRes: Bool, upres: Int) -> String { "devS_\(superRes ? "sr" : "plain")_\(upres)" }
    private func devEstimate(_ key: String) -> Float {
        if let v = UserDefaults.standard.object(forKey: key) as? Float { return v }
        return key.hasSuffix("_4") ? 120 : (key.hasSuffix("_2") ? 75 : (key.contains("_sr_") ? 35 : devEstimate))
    }
    private func learnDev(_ key: String, took: Float) {
        UserDefaults.standard.set(min(max(0.6 * devEstimate(key) + 0.4 * took, 5), 400), forKey: key)
    }
    /// The frame in development, as a placeholder on the light table (its timer instead of a picture).
    var developing: PrintEntry? {
        guard busy, let start = devStart else { return nil }
        return PrintEntry(roll: roll, frame: framesShot, label: "in the darkroom",
                          url: URL(fileURLWithPath: "/developing"), stock: stock.name, bw: stock.blackAndWhite, taken: start)
    }
    /// LiDAR depth will come with the next frame (a Pro iPhone's wide camera): the LED says so.
    @Published private(set) var lidarLive = false
    #if !targetEnvironment(macCatalyst)
    private var lidarWatch: Any?
    #endif
    #if !targetEnvironment(macCatalyst)
    /// Parallax (Android): after the shot, two guided side frames with ARKit for the scene's depth.
    let parallaxAvailable = ParallaxCapture.available
    /// The deck's depth slide: OFF (a quick single frame), LIDR (the LiDAR's measured depth in the
    /// one shot: Pro phones only, their default), PRLX (the guided glide, with LiDAR where there is).
    @Published private(set) var depthMode: DepthMode = {
        if let m = UserDefaults.standard.string(forKey: "depthMode").flatMap(DepthMode.init) { return m }
        return (UserDefaults.standard.object(forKey: "parallax") as? Bool ?? ParallaxCapture.available) ? .parallax : .off
    }()
    /// The slide's stops on this phone (LIDR only where there's a LiDAR scanner).
    var depthStops: [DepthMode] { rig.hasLiDAR ? [.off, .lidar, .parallax] : [.off, .parallax] }
    var parallaxOn: Bool { depthMode == .parallax }
    func setDepthMode(_ m: DepthMode) {
        guard m != depthMode else { return }
        depthMode = m
        UserDefaults.standard.set(m.rawValue, forKey: "depthMode")
        rig.lidarEnabled = m != .off
        rig.mount(framing)                       // with or without the LiDAR, as the stop says
    }
    @Published private(set) var parallaxIntroSeen = UserDefaults.standard.bool(forKey: "parallaxIntro")
    /// The capture running (the finder shows it).
    @Published private(set) var parallax: ParallaxCapture?

    func dismissParallaxIntro() { parallaxIntroSeen = true; UserDefaults.standard.set(true, forKey: "parallaxIntro") }
    #endif
    /// The rangefinder sweep running after the shot: the mirror stays up (HOLD STEADY).
    @Published private(set) var sweeping = false
    /// The depth-of-field preview lever held: the finder shows the lens's blur at the set aperture.
    @Published var dofPreview = false
    @Published var message: String?
    @Published private(set) var prints: [PrintEntry] = []
    /// The light table's DNG switch: a linear DNG of each print beside its JPEG (lens, not film).
    @Published private(set) var dngOut: Bool = UserDefaults.standard.object(forKey: "dng") as? Bool ?? true
    func toggleDng() { dngOut.toggle(); prefs.set(dngOut, forKey: "dng"); Feel.shared.click() }
    /// The RAW switch (Android 0.1.9): the camera's own untouched DNG into the gallery beside the print.
    @Published private(set) var rawOut: Bool = UserDefaults.standard.object(forKey: "rawOut") as? Bool ?? false
    func toggleRaw() { rawOut.toggle(); prefs.set(rawOut, forKey: "rawOut"); Feel.shared.click() }
    /// Keepers, ringed in red china marker on the light table (by print file name).
    @Published private(set) var marked: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "marked") ?? [])
    /// The last development's subject distance (the LED's AF reading), metres.
    @Published private(set) var subjectM: Float?

    // The Mac's stand-in for the camera: a frame of the test roll in the finder.
    @Published private(set) var frames: [TestRoll.Frame] = []
    @Published private(set) var frameIndex = 0
    @Published private(set) var live: CGImage?
    /// The scene's brightness as metered, EV at ISO 100 (Android Rig.sceneEV); on the Mac, from
    /// the test frame's own exposure (its EXIF aperture, time and ISO).
    @Published private(set) var sceneEV: Float?
    nonisolated(unsafe) private static let developer = Developer()
    #if !targetEnvironment(macCatalyst)
    /// The phone's cameras (untested until the iPhone is at hand).
    let rig = PhoneRig()
    private var rigWatch: Any?
    #endif
    /// The finder's live depth (the split prism, the DOF preview).
    private(set) var liveDepth: LiveDepth?
    /// The test frame standing in for the camera's live frames on the Mac: the whole picture, the lens's crop.
    let testLive = LiveFrames()
    /// The frames the finder draws and the live depth reads.
    var finderFrames: LiveFrames? {
        #if targetEnvironment(macCatalyst)
        return testLive
        #else
        return rig.live
        #endif
    }

    init() {
        let p = UserDefaults.standard
        let fifty = lensCollections.flatMap(\.lenses).firstIndex { $0.name == "Ohi Kor 50mm f/1.4" } ?? 0
        lensIndex = p.object(forKey: "lens") as? Int ?? fifty
        aperturePos = p.object(forKey: "aperture") as? Float ?? 0
        focusPos = p.object(forKey: "focus") as? Float ?? .nan
        shutterPos = p.object(forKey: "shutter") as? Float ?? 7
        stockIndex = p.object(forKey: "stock") as? Int ?? 1
        push = p.object(forKey: "push") as? Int ?? 0
        filterIndex = p.object(forKey: "filter") as? Int ?? 0
        framesShot = p.object(forKey: "frames") as? Int ?? 0
        roll = p.object(forKey: "roll") as? Int ?? 1
        counterShows = p.object(forKey: "frames") as? Int ?? 0
        // Launch settings for tests and screenshots: part of a name.
        let env = ProcessInfo.processInfo.environment
        if let q = env["VS_LENS"]?.lowercased(), let i = bag.firstIndex(where: { $0.name.lowercased().contains(q) }) { lensIndex = i }
        if let q = env["VS_STOCK"]?.lowercased(), let i = filmStocks.firstIndex(where: { $0.name.lowercased().contains(q) }) { stockIndex = i }
        if let q = env["VS_FILTER"]?.lowercased(), let i = lensFilters.firstIndex(where: { $0.name.lowercased().contains(q) }) { filterIndex = i }
        if let f = env["VS_F"].flatMap(Float.init), let i = lens.apertureStops.firstIndex(where: { abs($0 - f) < 0.05 }) { aperturePos = Float(i) }
        if let m = env["VS_FOCUS_M"].flatMap(Float.init) { focusPos = lens.focusPosition(m) }
        if env["VS_AF"] != nil { focusPos = .nan }
        if env["VS_DOF"] != nil { dofPreview = true }          // the DOF lever held, for checks
        if let t = env["VS_TILT"].flatMap(Float.init) { tiltY = t }
        if let m = env["VS_SHIFT"].flatMap(Float.init) { shiftY = m }
        if let t = env["VS_SHUTTER"], let i = shutterSpeeds.firstIndex(where: { $0.label == t }) { shutterPos = Float(i) }
        rollEnded = framesLeft <= 0; endOffered = rollEnded
        // the whole table at once: only the album's list and the index are read (thumbnails come when drawn)
        loadPrints()
        #if !targetEnvironment(macCatalyst)
        // a print deleted in Photos (or added) while the app is open: the table follows
        galleryWatch = GalleryWatch(developing: { [weak self] in self?.busy ?? false }, refresh: { [weak self] in self?.loadPrints() })
        galleryWatch?.start()
        #endif
    }
    #if !targetEnvironment(macCatalyst)
    private var galleryWatch: GalleryWatch?
    #endif

    var lens: Lens { bag[min(lensIndex, bag.count - 1)] }
    var stock: FilmStock { filmStocks[min(stockIndex, filmStocks.count - 1)] }
    var filter: LensFilter { lensFilters[min(filterIndex, lensFilters.count - 1)] }
    /// A roll's extra frames squeezed past the box count (Android 0.1.21: 0, 1 or 2, chosen at loading;
    /// the counter doesn't tell, so they're a surprise).
    @Published private(set) var rollExtra: Int = UserDefaults.standard.object(forKey: "extra") as? Int ?? 1
    var framesLeft: Int { stock.exposures + rollExtra - framesShot }
    /// What the frames LED shows: the box count left.
    var framesShown: Int { max(0, stock.exposures - framesShot) }
    /// The film's run out: the winder stops short, and the film shelf is offered once.
    @Published var rollEnded = false
    var endOffered = false
    /// How much the mounted lens breathes at its focus (Android 0.1.21): its field narrows (>1) or
    /// widens as it focuses closer, by its breathing over the magnification; the finder shows it and
    /// the print is cropped as it showed.
    func breathing(crop: Float) -> Float {
        #if targetEnvironment(macCatalyst)
        let live: Float? = nil
        #else
        let live = rig.focusDioptres
        #endif
        let d = max(focusM.map { $0.isInfinite ? 0 : 1 / $0 } ?? live ?? 0, 0)
        let fd = lens.focalMM * d
        let mag = fd < 900 ? fd / (1000 - fd) : 9
        return min(max(1 + lens.breathing * mag, max(0.5, 1 / max(crop, 0.01))), 2)
    }
    var ratedEI: Float { stock.iso * pow(2, Float(push)) }

    /// The f-number under the aperture ring's index (between clicks the iris moves evenly in stops).
    var fNumber: Float {
        let s = lens.apertureStops
        if s.count == 1 { return s[0] }
        let p = min(max(aperturePos, 0), Float(s.count - 1))
        let i = min(max(Int(p), 0), s.count - 2)
        return s[i] * pow(s[i + 1] / s[i], p - Float(i))
    }

    /// The focus ring's distance in metres (nil: on the tapped subject), interpolated in dioptres.
    var focusM: Float? {
        if focusPos.isNaN { return nil }
        let m = lens.focusMarks
        let p = min(max(focusPos, 0), Float(m.count - 1))
        let i = min(Int(p), m.count - 2)
        let d0 = 1 / m[i], d1 = 1 / m[i + 1]
        let d = d0 + (d1 - d0) * (p - Float(i))
        return d <= 1e-4 ? .infinity : 1 / d
    }

    var shutterSeconds: Float {
        let i = min(max(shutterPos, 0), Float(shutterSpeeds.count - 1))
        let a = min(Int(i), shutterSpeeds.count - 2)
        return shutterSpeeds[a].seconds * pow(shutterSpeeds[a + 1].seconds / shutterSpeeds[a].seconds, i - Float(a))
    }

    /// The camera the lens shoots from (on the Mac: the test roll's).
    var framing: Framing? { framing(of: lens) }

    /// How this body's cameras would frame a lens (the bag).
    func framing(of l: Lens) -> Framing? {
        #if targetEnvironment(macCatalyst)
        return framingFor(l, cameras: [TestRoll.camera])
        #else
        return framingFor(l, cameras: rig.cameras)
        #endif
    }

    /// The phone: start the cameras, mount the lens, follow the camera's meter.
    func startCamera() async {
        #if !targetEnvironment(macCatalyst)
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        holdWatch = NotificationCenter.default.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) { _ in
            _ = BodyModel.heldOrientation()          // keep the last real hold while it's picked up and put down
        }
        await rig.start()
        if rig.hasLiDAR && UserDefaults.standard.string(forKey: "depthMode") == nil { depthMode = .lidar }
        if !rig.hasLiDAR && depthMode == .lidar { depthMode = .parallax }
        rig.lidarEnabled = depthMode != .off
        rig.mount(framing)
        driveLens()
        let ld = LiveDepth(frames: rig.live)
        ld.focalOverLong = (framing?.camera.f36 ?? 26) / 36
        liveDepth = ld
        ld.start()
        rigWatch = rig.$sceneEV.receive(on: DispatchQueue.main).sink { [weak self] ev in self?.sceneEV = ev }
        lidarWatch = rig.$lidarLive.receive(on: DispatchQueue.main).sink { [weak self] on in self?.lidarLive = on }
        Diagnostics.note("start: " + Diagnostics.device)
        print("[rig] cameras: " + rig.cameras.map { String(format: "%@ f36 %.1f mm %dx%d", $0.name, $0.f36, $0.longPx, $0.shortPx) }.joined(separator: ", "))
        if let n = ProcessInfo.processInfo.environment["VS_SHOOT"].flatMap(Int.init), n > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.shoot() }
        }
        #endif
    }

    /// Reciprocity failure past 1/4 s: film answers less than the time suggests (meters don't know).
    func reciprocity(_ t: Float) -> Float { t <= 0.25 ? 0 : (stock.blackAndWhite ? 0.5 : 0.25) * log2(t / 0.25) }

    /// Stops over (+) or under (-): the scene's EV against the f-number and speed at the rated EI,
    /// less the filter's light and reciprocity.
    func exposureStops(_ ev: Float) -> Float {
        let n = fNumber, t = shutterSeconds
        return ev - (log2(n * n / t) - log2(ratedEI / 100)) - filter.stops - reciprocity(t)
    }

    /// Where on the shutter scale the meter's needle points (the speed for a correct exposure).
    func meteredShutterPos(_ ev: Float) -> Float {
        let n = fNumber
        let tStar = n * n / pow(2, ev - filter.stops + log2(ratedEI / 100))
        let logs = shutterSpeeds.map { log2($0.seconds) }
        let lt = log2(tStar)
        if lt >= logs[0] { return -(lt - logs[0]) }
        for i in 0..<(logs.count - 1) where lt <= logs[i] && lt >= logs[i + 1] { return Float(i) + (logs[i] - lt) / (logs[i] - logs[i + 1]) }
        return Float(logs.count - 1) + (logs[logs.count - 1] - lt)
    }

    func mount(_ index: Int) {
        guard index != lensIndex else { return }
        let n = fNumber
        lensIndex = index; prefs.set(index, forKey: "lens")
        // keep the f-number where the new lens has it, else its nearest stop
        let stops = lens.apertureStops
        aperturePos = Float(stops.indices.min { abs(log2(stops[$0] / n)) < abs(log2(stops[$1] / n)) } ?? 0)
        focusPos = .nan
        tiltX = 0; tiltY = 0; shiftX = 0; shiftY = 0
        Feel.shared.play(.lens)
        #if targetEnvironment(macCatalyst)
        refreshLive()
        #else
        rig.mount(framing)
        driveLens()
        liveDepth?.focalOverLong = (framing?.camera.f36 ?? 26) / 36
        #endif
    }

    /// The film going in (Android 0.1.22): the loading's sound, its start and end. A first frame shot
    /// before it's done is fogged, the more the sooner.
    private var loadingFrom = Date.distantPast, loadingUntil = Date.distantPast
    private func loadingLeft() -> Float {
        let now = Date()
        guard now < loadingUntil, loadingUntil > loadingFrom else { return 0 }
        return Float(loadingUntil.timeIntervalSince(now) / loadingUntil.timeIntervalSince(loadingFrom))
    }

    /// `silent`: a roll that loads itself when the last one runs out (no sound, so never fogged).
    func load(stock index: Int, push p: Int, silent: Bool = false) {
        stockIndex = index; push = p; framesShot = 0; counterShows = 0; roll += 1
        rollExtra = [0, 1, 1, 2].randomElement()!; rollEnded = false; endOffered = false
        prefs.set(index, forKey: "stock"); prefs.set(p, forKey: "push"); prefs.set(0, forKey: "frames"); prefs.set(roll, forKey: "roll")
        prefs.set(rollExtra, forKey: "extra")
        loadingFrom = .distantPast; loadingUntil = .distantPast
        if !silent {
            let ms = Feel.shared.play(.film)
            loadingFrom = Date(); loadingUntil = loadingFrom.addingTimeInterval(ms / 1000)
        }
    }

    func toggleMark(_ p: PrintEntry) {
        if marked.contains(p.id) { marked.remove(p.id) } else { marked.insert(p.id) }
        prefs.set(Array(marked), forKey: "marked")
        Feel.shared.click()
    }

    func setFilter(_ index: Int) { filterIndex = index; prefs.set(index, forKey: "filter"); Feel.shared.click() }

    func centreMovements() { tiltX = 0; tiltY = 0; shiftX = 0; shiftY = 0; Feel.shared.click() }

    /// A tilt lens steered round the focus point: circling it turns the plane of focus, moving
    /// out tilts more, in less (Android Body.steerTilt). Angles in screen radians (y down).
    func steerTilt(dAngle: Float, dRadius: Float, fingerAngle: Float) {
        guard let maxD = lens.tiltRange else { return }
        var mag = hypot(tiltX, tiltY)
        var ang = mag > 0.05 ? atan2(-tiltY, tiltX) : fingerAngle
        ang += dAngle
        mag = min(max(mag + dRadius * maxD * 2.5, 0), maxD)
        tiltX = mag * cos(ang); tiltY = -mag * sin(ang)
    }

    /// Pinched: the sharp band wider (less tilt) or narrower (more), its angle kept.
    func scaleTilt(_ f: Float) {
        guard let maxD = lens.tiltRange else { return }
        let mag = hypot(tiltX, tiltY)
        if mag < 0.05 { return }
        let k = min(max(mag * f, 0.1), maxD) / mag
        tiltX *= k; tiltY *= k
    }

    /// A shift lens moved by a drag on the finder (fractions of its size: a full width is the whole travel).
    func moveShift(_ dx: Float, _ dy: Float) {
        guard let maxMM = lens.shiftRange else { return }
        shiftX = min(max(shiftX + dx * maxMM * 2, -maxMM), maxMM)
        shiftY = min(max(shiftY - dy * maxMM * 2, -maxMM), maxMM)
    }

    #if !targetEnvironment(macCatalyst)
    // MARK: focus calibration (per phone camera)

    /// A guided calibration in progress: step 0 infinity, 1 and 2 the measured targets.
    struct CalibrationRun {
        let camera: PhoneCamera
        var step = 0
        var cal = FocusCalibration()
        let restoreLens: Int
        var note: String?
        var busy = false
        /// The distances suggested for the targets.
        var suggested: [Float] { camera.name == "telephoto" ? [1.5, 5] : [1, 3] }
    }
    @Published var calibration: CalibrationRun?
    @Published var calibrationMetres = ""

    /// Calibrate a camera: a lens it frames whole is mounted (the previous one comes back after).
    func startCalibration(_ cam: PhoneCamera) {
        let restore = lensIndex
        let pick = bag.indices.filter { framing(of: bag[$0])?.camera.id == cam.id }
            .min { (framing(of: bag[$0])?.crop ?? 9) < (framing(of: bag[$1])?.crop ?? 9) }
        if let i = pick { mount(i) }
        focusPos = .nan
        calibration = CalibrationRun(camera: cam, restoreLens: restore)
        calibrationMetres = ""
    }

    /// SET: read where the lens came to rest and take the step.
    func calibrationSet() {
        guard var run = calibration, !run.busy else { return }
        var metres: Float?
        if run.step > 0 {
            metres = Float(calibrationMetres.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
            guard let m = metres, m >= 0.1, m <= 50 else { run.note = "type the target's distance in metres (0.1 to 50)"; calibration = run; return }
        }
        run.busy = true; run.note = "holding still while the lens settles…"; calibration = run
        Task { @MainActor in
            guard var r = self.calibration else { return }
            r.busy = false
            guard let pos = await self.rig.settledLensPosition() else {
                r.note = "the lens didn't settle: tap the target again, then SET"; self.calibration = r; return
            }
            if r.step == 0 {
                r.cal.infinity = pos
                print(String(format: "[calibrate] %@: infinity at lens %.3f", r.camera.name, pos))
            } else if let m = metres {
                r.cal.targets.append(.init(metres: m, lens: pos))
                print(String(format: "[calibrate] %@: %.2f m at lens %.3f", r.camera.name, m, pos))
            }
            r.cal.save(r.camera.id)
            r.step += 1
            self.calibrationMetres = ""
            if r.step >= 3 {
                if let f = r.cal.fit {
                    r.note = String(format: "calibrated: k %.3f, curve %.4f · infinity %.3f", f.k1, f.k2, r.cal.infinity ?? 0)
                } else {
                    r.note = "those readings don't make a lens: REDO from the bag's Focus shelf"
                }
            } else { r.note = nil }
            self.calibration = r
        }
    }

    /// DONE (or cancel): the previous lens back.
    func endCalibration() {
        guard let run = calibration else { return }
        calibration = nil
        if run.restoreLens != lensIndex { mount(run.restoreLens) }
    }
    #endif

    #if !targetEnvironment(macCatalyst)
    /// The rangefinder sweep after the shot (a calibrated camera only): a few textured points of
    /// the frame focused on and measured while the camera is held as it was; discarded if it
    /// turned more than a twelfth of the lens's field of view meanwhile.
    func runSweep(jpeg: URL, crop: Float, lens focalMM: Float, ringM: Float?, tap: (Float, Float)) async -> [FocusSample] {
        guard let id = rig.cameraID, FocusCalibration.load(id).isCalibrated else { return [] }
        sweeping = true
        defer { sweeping = false }
        let steady = Sweep.Steadiness()
        steady.start()
        let pts = await Task.detached { Sweep.points(jpeg, crop: crop) }.value
        let swept = await rig.sweep(pts, ringM: ringM, tap: tap)
        steady.stop()
        let fov = 2 * atan(18 / Double(focalMM)) * 180 / .pi
        if steady.degrees > fov / 12 {
            Diagnostics.note(String(format: "sweep discarded: the camera turned %.2f degrees (allowed %.2f)", steady.degrees, fov / 12))
            return []
        }
        return swept
    }
    #endif

    /// The ring turns the phone's own lens too: what the camera sees sharp is what the ring says
    /// (tap focus hands it back to autofocus).
    func driveLens() {
        #if !targetEnvironment(macCatalyst)
        if let m = focusM { rig.setFocus(metres: m) }
        #endif
    }

    func tapFocus(_ x: Float, _ y: Float) {
        focusX = min(max(x, 0), 1); focusY = min(max(y, 0), 1)
        focusPos = .nan
        #if !targetEnvironment(macCatalyst)
        rig.focus(atFieldX: focusX, y: focusY)
        #endif
    }

    // MARK: the test roll (Mac)

    func loadTestRoll() {
        frames = TestRoll.frames()
        let want = ProcessInfo.processInfo.environment["VS_FRAME"]
        let start = want.flatMap { w in Int(w).map { $0 - 1 } ?? frames.firstIndex { $0.name.contains(w) } } ?? 0
        frameIndex = min(max(start, 0), max(frames.count - 1, 0))
        refreshLive()
        // `VS_SHOOT=<n>`: press the shutter n times (a frame further along the test roll each time), for tests.
        if let n = ProcessInfo.processInfo.environment["VS_SHOOT"].flatMap(Int.init), n > 0 { autoShoot(n) }
    }

    func stepFrame(_ d: Int) {
        guard !frames.isEmpty else { return }
        frameIndex = (frameIndex + d + frames.count) % frames.count
        refreshLive()
    }

    /// The finder's live picture: the test frame's JPEG cropped to the lens's field.
    func refreshLive() {
        guard !frames.isEmpty else { live = nil; return }
        let jpg = frames[frameIndex].raw16.deletingPathExtension().appendingPathExtension("jpg")
        let crop = framing?.crop ?? 0
        Task.detached(priority: .userInitiated) {
            guard let src = CGImageSourceCreateWithURL(jpg as CFURL, nil),
                  let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                           kCGImageSourceCreateThumbnailWithTransform: true,
                                                                           kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary) else { return }
            let r = Developer.cropRect(thumb.width, thumb.height, crop)
            let cropped = thumb.cropping(to: CGRect(x: r.x, y: r.y, width: r.w, height: r.h)) ?? thumb
            // An ordinary 8-bit bitmap: SwiftUI's layer effects (the eyepiece) can't capture
            // ImageIO's lazily decoded images, which then show as black.
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            guard let ctx = CGContext(data: nil, width: cropped.width, height: cropped.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
            guard let img = ctx.makeImage() else { return }
            // the phone's auto-exposure for this frame: EV = log2(N^2 / t) - log2(ISO / 100)
            var ev: Float?
            if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
               let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
               let n = (exif[kCGImagePropertyExifFNumber] as? NSNumber)?.floatValue,
               let t = (exif[kCGImagePropertyExifExposureTime] as? NSNumber)?.floatValue,
               let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.floatValue, t > 0, iso > 0 {
                ev = log2(n * n / t) - log2(iso / 100)
            }
            let meteredEV = ev
            // the whole frame as a mipmapped texture, the lens's field in it: as the phone's live frames
            let tw = thumb.width, th = thumb.height
            let full = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: tw * 4,
                                 space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            full?.draw(thumb, in: CGRect(x: 0, y: 0, width: tw, height: th))
            let gpu = GPU.shared
            let tex = gpu.texture(tw, th, .rgba8Unorm, mips: true, usage: .shaderRead)
            if let data = full?.data {
                tex.replace(region: MTLRegionMake2D(0, 0, tw, th), mipmapLevel: 0, withBytes: data, bytesPerRow: tw * 4)
                if let cb = gpu.queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
                    blit.generateMipmaps(for: tex); blit.endEncoding(); cb.commit(); cb.waitUntilCompleted()
                }
            }
            let uv = SIMD4<Float>(Float(r.x) / Float(tw), Float(r.y) / Float(th), Float(r.w) / Float(tw), Float(r.h) / Float(th))
            await MainActor.run {
                self.live = img; self.sceneEV = meteredEV
                self.testLive.texture = tex; self.testLive.uvRect = uv
                if self.liveDepth == nil {
                    let ld = LiveDepth(frames: self.testLive)
                    ld.focalOverLong = TestRoll.focalOverLong
                    self.liveDepth = ld
                    ld.start()
                }
            }
        }
    }

    private func autoShoot(_ n: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if self.busy { self.autoShoot(n); return }
            self.shoot()
            if n > 1 { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.waitThenShoot(n - 1) } }
        }
    }
    private func waitThenShoot(_ n: Int) {
        if busy { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.waitThenShoot(n) }; return }
        stepFrame(1)
        autoShoot(n)
    }

    // MARK: the shutter

    /// Everything set on the camera for this frame, as it is at the shutter (Android 10e95c9 shotRecord).
    private func shotRecord(roll r: Int, frame f: Int, label: String, framing fr: Framing, breathe: Float, stops: Float,
                            fogLeft: Float, endKind: RollEnds.Kind) -> ShotRecord {
        typealias J = JSONValue
        let t = shutterSeconds, n = fNumber, fm = focusM
        let dial = shutterSpeeds[min(max(Int(shutterPos.rounded()), 0), shutterSpeeds.count - 1)].label
        let iso8601: DateFormatter = { let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"; return d }()
        let now = Date()
        #if targetEnvironment(macCatalyst)
        let parallax = false
        #else
        let parallax = parallaxOn
        #endif
        var kv: [(String, J)] = [
            ("roll", .int(r)), ("frame", .int(f)), ("stock", .str(stock.name)), ("push", .int(push)), ("bw", .bool(stock.blackAndWhite)), ("label", .str(label)),
            ("app", .obj([("name", .str("Vintage Snap")), ("version", .str(ShotRecord.appVersion))])),
            ("taken", .str(iso8601.string(from: now))),
            ("lens", .obj([("name", .str(lens.name)), ("focalMM", .r(lens.focalMM, 1)), ("maxAperture", .r(lens.maxAperture, 2)), ("minAperture", .r(lens.minAperture, 1))])),
            ("aperture", .r(n, 2)),
            ("shutter", .obj([("dial", .str(dial)), ("seconds", .r(t, 6))])),
            ("film", .obj([("name", .str(stock.name)), ("boxISO", .int(Int(stock.iso))), ("ratedEI", .r(ratedEI, 1)), ("push", .int(push)),
                           ("exposures", .int(stock.exposures)), ("blackAndWhite", .bool(stock.blackAndWhite))])),
            // rangefinderPoints is added when the sweep's samples come in
            ("focus", .obj([("mode", .str(fm == nil ? "auto" : "manual")), ("ringM", fm == nil ? .null : (fm!.isInfinite ? .str("infinity") : .r(fm!, 3))),
                            ("pointX", .r(focusX)), ("pointY", .r(focusY))])),
            ("filter", filter.group == "none" ? .null : .obj([("name", .str(filter.name)), ("stops", .r(filter.stops, 2))])),
        ]
        if lens.tiltRange != nil { kv.append(("tiltDeg", .arr([.r(tiltX, 2), .r(tiltY, 2)]))) }
        if lens.shiftRange != nil { kv.append(("shiftMM", .arr([.r(shiftX, 2), .r(shiftY, 2)]))) }
        kv.append(("exposure", .obj([("stopsFromMeter", .r(stops, 2)), ("reciprocityStops", .r(reciprocity(t), 2))])))
        kv.append(("capture", .obj([("phoneCamera", .str(fr.camera.id)), ("crop", .r(fr.crop * breathe, 4)), ("focusBreathing", .r(breathe, 4)),
                                    ("burstSuperRes", .bool(fr.superRes)), ("mlUpres", .int(upresInUse)), ("parallax", .bool(parallax)),
                                    ("dng", .bool(dngOut)), ("cameraRaw", .bool(rawOut))])))
        if endKind != .none { kv.append(("rollEnd", .obj([("kind", .str(endKind == .firstFrame ? "FirstFrame" : "Tail")), ("loadingLeft", .r(fogLeft, 2))]))) }
        return ShotRecord(json: .obj(kv), lensName: lens.name, focalMM: lens.focalMM, maxAperture: lens.maxAperture,
                          fNumber: n, shutterSeconds: t, ratedISO: Int(ratedEI.rounded()), exposureStops: stops,
                          stockName: stock.name, push: push, filterName: filter.group == "none" ? nil : filter.name, taken: now)
    }

    func shoot() {
        if busy { return }
        // the end of the roll: a fresh one of the same stock and rating, this frame its first (Android 0.1.16)
        if framesLeft <= 0 { load(stock: stockIndex, push: push, silent: true) }
        #if targetEnvironment(macCatalyst)
        guard !frames.isEmpty, let fr = framing else { message = "no camera frames this lens"; return }
        #else
        guard let fr = framing else { message = "no camera frames this lens"; return }
        #endif
        Feel.shared.clunk()
        Feel.shared.fire(shutterSeconds: shutterSeconds)
        busy = true; message = nil
        let devK = devKey(superRes: fr.superRes, upres: upresInUse)
        devStart = Date(); devSet = devEstimate(devK)
        ChassisEnv.shared.holdThroughCapture()           // the reflected world keeps its scene while the preview is black
        let breathe = breathing(crop: fr.crop)            // the view as the finder showed it
        let fogLeft = framesShot == 0 ? loadingLeft() : 0  // shot while the film was still going in
        #if targetEnvironment(macCatalyst)
        let frame = frames[frameIndex]
        let negative = frame.raw16
        let focalOverLong = TestRoll.focalOverLong
        #else
        let negative = Self.negativesDir.appendingPathComponent(String(format: "R%03d_F%02d", roll, framesShot + 1)).appendingPathExtension("raw16")
        let focalOverLong = fr.camera.f36 / 36
        #endif
        let jpeg = negative.deletingPathExtension().appendingPathExtension("jpg")
        var job = DevelopJob(jpeg: jpeg, raw16: negative, focusX: focusX, focusY: focusY, lens: lens, fNumber: fNumber,
                             crop: fr.crop * breathe, focalOverLong: focalOverLong, focusM: focusM,
                             // `VS_STOPS`: develop at these stops, for checks (Android's redevelop uses 0)
                             exposureStops: ProcessInfo.processInfo.environment["VS_STOPS"].flatMap(Float.init) ?? sceneEV.map { exposureStops($0) } ?? 0,
                             tiltDeg: SIMD2(tiltX, tiltY), shiftMM: SIMD2(shiftX, shiftY),
                             stock: stock, push: push, reciprocity: reciprocity(shutterSeconds), filter: filter, upres: upresInUse)
        #if !targetEnvironment(macCatalyst)
        // The ring drives the phone's lens. On autofocus a calibrated camera's lens says how far the
        // tapped subject is (the scale's anchor, checked against Metric3D); an uncalibrated one only
        // logs its position (lensPosition is unitless and not linear in dioptres).
        job.ringDrivesLens = true
        if focusM == nil {
            if let d = rig.focusDioptres {
                job.cameraFocusD = d
                print(String(format: "[shoot] calibrated lens: %.2f m", 1 / max(d, 1e-3)))
            } else {
                print(String(format: "[shoot] lens position %.3f (camera not calibrated)", rig.lensPosition))
            }
        }
        #endif
        let move = lens.tiltRange != nil && (tiltX != 0 || tiltY != 0) ? String(format: " · tilt %.0f°", hypot(tiltX, tiltY))
            : (lens.shiftRange != nil && (shiftX != 0 || shiftY != 0) ? String(format: " · shift %.0f/%.0f mm", shiftX, shiftY) : "")
        let label = "Roll \(roll) · frame \(framesShot + 1) · \(lens.name) f/\(fLabel(fNumber))" + move + (filter.group == "none" ? "" : " + \(filter.name)") + " · \(stock.name)"
        framesShot += 1; prefs.set(framesShot, forKey: "frames")
        let (r, f) = (roll, framesShot)
        // the roll's ends: the first frame's light leak; the squeezed-in last frame's tail, now and then
        let endKind: RollEnds.Kind = f == 1 && fogLeft > 0 ? .firstFrame
            : (rollExtra > 0 && f == stock.exposures + rollExtra && (r * 31 + f) % 5 < 3 ? .tail : .none)
        let endSeed = Int64(r) * 1_000_003 + Int64(f), endBW = stock.blackAndWhite
        if framesLeft <= 0 { rollEnded = true }           // the crank stops: the film's run out
        let wantDng = dngOut, wantRaw = rawOut, rated = push
        var shot = shotRecord(roll: r, frame: f, label: label, framing: fr, breathe: breathe, stops: job.exposureStops,
                              fogLeft: fogLeft, endKind: endKind)
        var info = PrintInfo(roll: r, frame: f, label: label, stock: stock.name, bw: stock.blackAndWhite, source: jpeg.path, crop: fr.crop)
        // the ring as set (infinity as -1; nil: autofocus) and where the phone's lens stood
        info.focusM = focusM.map { $0.isInfinite ? -1 : $0 }
        #if !targetEnvironment(macCatalyst)
        info.lensPosition = rig.lensPosition
        #endif
        // the film advance after the release (the whole-release recording's length is the speed);
        // the counter turns with the lever (Android 0.1.4: 500 ms in, a 600 ms ease)
        let shown = framesShot
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.35, Double(shutterSeconds) + 0.15)) {
            Feel.shared.play(.advance, volume: 0.8)
            withAnimation(.easeInOut(duration: 0.6).delay(0.5)) { self.counterShows = shown }
        }
        let develop: @Sendable ([FocusSample]) -> Void = { samples in
          Task.detached(priority: .userInitiated) {
            var job = job, shot = shot
            job.focusSamples = samples
            if case .obj(var kv) = shot.json, let i = kv.firstIndex(where: { $0.0 == "focus" }), case .obj(var fk) = kv[i].1 {
                fk.append(("rangefinderPoints", .int(samples.count))); kv[i].1 = .obj(fk); shot.json = .obj(kv)
            }
            do {
                let res = try Self.developer.develop(job)
                shot.developedM = 1 / max(res.focusD, 1e-3)
                let mask = endKind == .none ? nil
                    : RollEnds.Mask(kind: endKind, w: res.print.width, h: res.print.height, seed: endSeed, bw: endBW, amount: fogLeft)
                let (img, url) = try Self.savePrint(res.print, roll: r, frame: f, shot: shot, mask: mask)
                Self.dumpForChecks(res, negative: negative)
                try? JSONEncoder().encode(info).write(to: url.deletingPathExtension().appendingPathExtension("json"))
                if wantDng {
                    try? LinearDNG.write(res.linear, to: url.deletingPathExtension().appendingPathExtension("dng"), mask: mask, preview: img,
                                         make: CameraModel.ohiKorS3.make, model: CameraModel.ohiKorS3.model, software: shot.software,
                                         description: shot.description, exif: shot.dngTags, serial: CameraModel.ohiKorS3.serial)
                }
                var assetID: String? = nil
                #if !targetEnvironment(macCatalyst)
                // the report: how this frame's distances were found, and its LiDAR depth kept for the tester to send
                Diagnostics.note("\(negative.deletingPathExtension().lastPathComponent): \(label) · distances from \(Self.developer.lastDepthSource) · "
                                 + "\(res.scale.log) · \(res.timings.map { Int($0.1) }.reduce(0, +)) ms")
                Diagnostics.keep(["lidar.f32", "lidar.json"].map { negative.deletingPathExtension().appendingPathExtension($0) })
                // into the gallery; once it's there the app keeps nothing of the frame (Android 0.1.9),
                // but checks (VS_DUMP, VS_KEEP) keep the negative
                let dngURL = url.deletingPathExtension().appendingPathExtension("dng")
                let camRaw = negative.deletingPathExtension().appendingPathExtension("dng")
                let fm = FileManager.default
                do {
                    assetID = try await Gallery.save(print: url, dng: wantDng && fm.fileExists(atPath: dngURL.path) ? dngURL : nil,
                                                     cameraRaw: wantRaw && fm.fileExists(atPath: camRaw.path) ? camRaw : nil)
                    var gone = [url, dngURL, url.deletingPathExtension().appendingPathExtension("json")]
                    let env = ProcessInfo.processInfo.environment
                    if env["VS_DUMP"] == nil && env["VS_KEEP"] == nil {
                        gone += (["jpg", "dng", "raw16", "rawmeta.json", "uw.jpg", "uw.json", "par", "burst.json"] + (0...8).map { "f\($0).raw16" }).map { negative.deletingPathExtension().appendingPathExtension($0) }
                    }
                    for u in gone { try? fm.removeItem(at: u) }
                    print("[gallery] saved \(url.lastPathComponent) to the album; the app's copies removed")
                    await MainActor.run { self.galleryWatch?.start() }       // Photos access may have been given just now
                } catch {
                    print("[gallery] save failed (\(error.localizedDescription)): the app keeps its copies")
                }
                #endif
                // its thumbnails, made from the print in hand; the app holds the medium one this session
                let fileKey = assetID == nil ? Thumbs.key(file: url) : nil
                let held = Thumbs.shared.seed(assetID.map(Thumbs.key(asset:)) ?? fileKey!, img) ?? Thumbs.fit(img, ThumbLevel.medium.px)
                print("[shoot] exposure \(String(format: "%+.1f", job.exposureStops)) stops by the meter and shutter")
                print("[shoot] \(label) in \(res.timings.map { Int($0.1) }.reduce(0, +)) ms · \(res.scale.log)")
                await MainActor.run {
                    self.prints.insert(PrintEntry(roll: r, frame: f, label: label, own: held, url: url, stock: info.stock, bw: info.bw,
                                                  source: URL(fileURLWithPath: jpeg.path), crop: fr.crop, taken: Date(), assetID: assetID, push: rated,
                                                  fileKey: fileKey), at: 0)
                    self.subjectM = 1 / max(res.focusD, 1e-3)
                    // the timer learns: est = 0.6 est + 0.4 actual
                    if let st = self.devStart { self.learnDev(devK, took: Float(Date().timeIntervalSince(st))) }
                    self.devStart = nil
                    self.busy = false
                    ChassisEnv.shared.holdThroughCapture()     // ...and while the camera comes back
                }
            } catch {
                await MainActor.run { self.message = "development failed: \(error.localizedDescription)"; self.busy = false }
            }
          }
        }
        #if targetEnvironment(macCatalyst)
        develop([])
        #else
        // the phone: take the negative first, then develop it as the test roll's are
        let lensFocal = lens.focalMM, ringM = focusM, tap = (focusX, focusY)
        print(String(format: "[shoot] lens position %.3f (%@)", rig.lensPosition, focusM.map { $0.isInfinite ? "ring at infinity" : String(format: "ring %.2f m", $0) } ?? "autofocus"))
        let hold = rig.heldAngle ?? Self.heldOrientation()
        rig.capture(dir: Self.negativesDir, name: negative.deletingPathExtension().lastPathComponent,
                    orientation: hold, crop: fr.crop * breathe) { result in
            switch result {
            case .success(let u):
                print("[rig] negative saved: \(u.lastPathComponent)")
                if let m = try? String(contentsOf: u.deletingPathExtension().appendingPathExtension("rawmeta.json"), encoding: .utf8) { print("[rig] meta: " + String(m.prefix(700))) }
                Task { @MainActor in
                    let samples = await self.runSweep(jpeg: jpeg, crop: fr.crop, lens: lensFocal, ringM: ringM, tap: tap)
                    // then the ultra-wide's view of the lights round the picture, still held steady
                    self.sweeping = true
                    _ = await self.rig.grabLightMap(name: negative.deletingPathExtension().lastPathComponent, dir: Self.negativesDir,
                                                    hero: fr, orientation: hold)
                    self.sweeping = false
                    // Parallax: two guided side frames, the camera lent to ARKit meanwhile
                    if self.parallaxOn && self.parallaxAvailable {
                        let subject = ringM.flatMap { $0.isFinite ? $0 : nil } ?? self.rig.focusDioptres.map { 1 / max($0, 0.05) } ?? self.subjectM ?? 2
                        let pc = ParallaxCapture(dir: Self.negativesDir.appendingPathComponent(negative.deletingPathExtension().lastPathComponent + ".par"),
                                                 subjectM: subject) { Feel.shared.fire(shutterSeconds: 1.0 / 60) }
                        self.rig.pause()
                        self.parallax = pc
                        let ok = await pc.run()
                        self.parallax = nil
                        self.rig.resume()
                        self.rig.mount(fr)
                        if !ok { self.message = "parallax not finished: this frame uses single-shot depth" }
                        else if !self.parallaxIntroSeen { self.dismissParallaxIntro() }
                    }
                    develop(samples)
                }
            case .failure(let e): Task { @MainActor in self.message = "the camera failed: \(e.localizedDescription)"; self.busy = false }
            }
        }
        #endif
    }

    /// `VS_DUMP=<folder>`: the RAW develop (half floats) and the print (8-bit RGBA) of this shot, named
    /// after its negative, to compare with the Android app's (scripts/compare_*.py).
    nonisolated private static func dumpForChecks(_ res: DevelopResult, negative: URL) {
        guard var dir = ProcessInfo.processInfo.environment["VS_DUMP"] else { return }
        #if !targetEnvironment(macCatalyst)
        // on a phone: the app's Documents/Dumps (pulled with devicectl device copy from)
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Dumps")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        dir = d.path
        #endif
        // the full-resolution depth as a PNG (near = white), to see how good the map is
        if let disp = res.disp {
            var f = [Float](repeating: 0, count: disp.width * disp.height)
            f.withUnsafeMutableBytes { disp.getBytes($0.baseAddress!, bytesPerRow: disp.width * 4, from: MTLRegionMake2D(0, 0, disp.width, disp.height), mipmapLevel: 0) }
            var g = f.map { UInt8(min(max($0 * 255, 0), 255)) }
            let cs = CGColorSpaceCreateDeviceGray()
            if let img = g.withUnsafeMutableBytes({ CGContext(data: $0.baseAddress, width: disp.width, height: disp.height, bitsPerComponent: 8, bytesPerRow: disp.width, space: cs, bitmapInfo: 0)?.makeImage() }),
               let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dir).appendingPathComponent("depth_\(negative.deletingPathExtension().lastPathComponent).png") as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(dst, img, nil); CGImageDestinationFinalize(dst)
            }
        }
        let name = negative.deletingPathExtension().lastPathComponent
        func read(_ t: MTLTexture) -> [Float16] {
            var px = [Float16](repeating: 0, count: t.width * t.height * 4)
            px.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: t.width * 8, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0) }
            return px
        }
        if let raw = developer.lastRaw {
            try? read(raw).withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: dir).appendingPathComponent("ios_\(name).f16")) }
        }
        let p8 = read(res.print).map { UInt8(min(max(Float($0) * 255 + 0.5, 0), 255)) }
        try? Data(p8).write(to: URL(fileURLWithPath: dir).appendingPathComponent("ios_print_\(name).rgba"))
        print(String(format: "[shoot] focus %.2f m, scale near %.2f m far %.2f m", 1 / max(res.focusD, 1e-3), res.scale.metres(1), res.scale.metres(0)))
        print("[shoot] dumped \(name) (\(res.print.width)x\(res.print.height)) · lights: " + res.lights.map { String(format: "(%.0f,%.0f e%.0f)", $0.x, $0.y, $0.luma) }.joined(separator: ", "))
    }

    nonisolated(unsafe) private static var lastHold = 90
    private var holdWatch: Any?

    /// How the phone is held, as the clockwise turn that makes the back camera's frame upright
    /// (the sensor's own top is the phone's right side held upright): 90 upright, 0 turned left,
    /// 180 turned right, 270 upside down. The body stays portrait; the photo follows the hold.
    static func heldOrientation() -> Int {
        #if !targetEnvironment(macCatalyst)
        // face up / down or unknown say nothing about the hold: the last real reading stands
        switch UIDevice.current.orientation {
        case .portrait: lastHold = 90
        case .landscapeLeft: lastHold = 0
        case .landscapeRight: lastHold = 180
        case .portraitUpsideDown: lastHold = 270
        default: break
        }
        return lastHold
        #else
        return 90
        #endif
    }

    /// The negatives (the camera's RAW, photo and metadata) on a phone: the app's Documents/Negatives.
    nonisolated static var negativesDir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Negatives")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Prints are saved as JPEGs (VINTAGESNAP_R###_F##.jpg) in the app's Documents/Prints on a phone
    /// (private to the app, shown in Files); on the Mac, which isn't sandboxed, under Application Support.
    nonisolated static var printsDir: URL {
        #if targetEnvironment(macCatalyst)
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("app.vintagesnap").appendingPathComponent("Prints")
        #else
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Prints")
        #endif
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    nonisolated private static func savePrint(_ tex: MTLTexture, roll: Int, frame: Int, shot: ShotRecord,
                                              mask: RollEnds.Mask? = nil) throws -> (CGImage, URL) {
        let w = tex.width, h = tex.height
        var px = [Float16](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { tex.getBytes($0.baseAddress!, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0) }
        var bytes = px.map { UInt8(min(max(Float($0) * 255 + 0.5, 0), 255)) }
        mask?.apply(&bytes)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let img = bytes.withUnsafeMutableBytes { p -> CGImage? in
            CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        }
        guard let image = img else { throw NSError(domain: "BodyModel", code: 1) }
        let url = printsDir.appendingPathComponent(String(format: "VINTAGESNAP_R%03d_F%02d.jpg", roll, frame))
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw NSError(domain: "BodyModel", code: 2) }
        var props = shot.printProperties
        props[kCGImageDestinationLossyCompressionQuality] = 0.92
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        CGImageDestinationFinalize(dest)
        return (image, url)
    }

    /// The light table's prints: the gallery album's on a phone (read again on opening and on
    /// return to the app, so a print deleted in Photos leaves the table), and any the app still
    /// holds (a save that failed); on the Mac, the Prints folder. Roll and frame come from the
    /// note in each print, else its sidecar, else its name; unnoted prints get pieced-together rolls.
    func loadPrints() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.printsDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        Task.detached(priority: .utility) {
            var out: [PrintEntry] = []
            // only the prints' notes are read here (a file's header); the pictures come from the thumbnail cache when drawn
            for u in files.filter({ $0.pathExtension == "jpg" }) {
                guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { continue }
                let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
                let (note, taken) = PrintNote.read(props)
                let n = u.deletingPathExtension().lastPathComponent    // VINTAGESNAP_R001_F02
                let parts = n.split(separator: "_")
                let info = (try? Data(contentsOf: u.deletingPathExtension().appendingPathExtension("json")))
                    .flatMap { try? JSONDecoder().decode(PrintInfo.self, from: $0) }
                let r = note?.roll ?? info?.roll ?? (parts.count > 1 ? Int(parts[1].dropFirst()) ?? 0 : 0)
                let f = note?.frame ?? info?.frame ?? (parts.count > 2 ? Int(parts[2].dropFirst()) ?? 0 : 0)
                let modified = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                out.append(PrintEntry(roll: r, frame: f, label: note?.label ?? info?.label ?? "Roll \(r) · frame \(f)", url: u,
                                      stock: note?.stock ?? info?.stock ?? "", bw: note?.bw ?? info?.bw ?? false,
                                      source: info?.source.map { URL(fileURLWithPath: $0) }, crop: info?.crop ?? 0,
                                      taken: taken ?? modified ?? Date(), push: note?.push, fileKey: Thumbs.key(file: u)))
            }
            var albumIDs: Set<String>? = []
            #if !targetEnvironment(macCatalyst)
            let held = Set(out.map(\.id))
            let album = await Gallery.prints()
            albumIDs = album.ids
            out += album.prints.filter { !held.contains($0.id) }
            #endif
            out.pieceTogetherRolls()
            out.sort { $0.taken > $1.taken }                        // newest first, as the deck's thumbnail wants
            // thumbnails of prints gone from the album (and the app) released; only when the album was read
            if albumIDs != nil { Thumbs.shared.prune(keep: Set(out.compactMap(\.thumbKey))) }
            let found = out
            await MainActor.run {
                // the pictures held in hand this session stay with their prints; all in one go, so the table settles once
                let own = Dictionary(self.prints.compactMap { p in p.own.map { (p.id, $0) } }, uniquingKeysWith: { a, _ in a })
                self.prints = found.map { var p = $0; if p.own == nil { p.own = own[p.id] }; return p }
            }
        }
    }

}
