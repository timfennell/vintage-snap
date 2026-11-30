#if !targetEnvironment(macCatalyst)
@preconcurrency import AVFoundation
import CoreVideo
import ImageIO
import Metal
import UIKit
import CoreImage

/// The iPhone's back cameras (Android camera/Rig.kt): each lens shoots from the physical camera
/// whose 35 mm-side focal length is the longest still no longer than the lens's, cropped to the
/// lens's 3:2 field. Live frames go to the eyepiece finder as Metal textures; the shutter takes a
/// Bayer RAW and the processed photo, saved as the Android app's negative (.raw16 +
/// .rawmeta.json + .jpg + .dng), so the same, checked pipeline develops it.
/// NOT YET TESTED ON A PHONE (written 2026-11-21 without one): see docs/PLAN.md.
final class PhoneRig: NSObject, ObservableObject, @unchecked Sendable {
    @MainActor @Published private(set) var cameras: [PhoneCamera] = []
    @MainActor @Published private(set) var status = "starting camera…"
    /// The scene's brightness as the camera's auto-exposure meters it, EV at ISO 100.
    @MainActor @Published private(set) var sceneEV: Float?
    let live = LiveFrames()

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "app.vintagesnap.rig")
    private var devices: [String: AVCaptureDevice] = [:]
    private var device: AVCaptureDevice?
    private let video = AVCaptureVideoDataOutput()
    private let photo = AVCapturePhotoOutput()
    private var textureCache: CVMetalTextureCache?
    private var crop: Float = 1
    private var pending: [Int64: Capture] = [:]
    private var bursts: [Int64: Capture] = [:]
    private var burstDone: [Int64: () -> Void] = [:]
    private var rawTypeInUse: OSType = 0
    private var evSmooth: Float?, evShown: Float = -99

    // MARK: LiDAR

    /// How LiDAR depth is taken with the wide camera: not at all (no LiDAR, another camera), in one
    /// shot with the RAW (the LiDAR device gives both), or as a depth-only frame straight after.
    enum LidarMode: CustomStringConvertible {
        case none, oneShot, followUp
        var description: String { self == .none ? "none" : (self == .oneShot ? "one shot" : "follow-up frame") }
    }
    private var lidarDevice: AVCaptureDevice?
    /// The phone has a LiDAR scanner (the deck's slide gains its LIDR stop).
    @MainActor @Published private(set) var hasLiDAR = false
    /// Whether frames take LiDAR depth (the slide's LIDR and PRLX stops; OFF leaves it out).
    var lidarEnabled = true
    private(set) var lidarMode = LidarMode.none
    /// For the body's LED: LiDAR depth will come with the next frame.
    @MainActor @Published private(set) var lidarLive = false
    private var depthShots: [Int64: Capture] = [:]
    private var depthDone: [Int64: (Capture) -> Void] = [:]
    /// The physical camera mounted (its focus calibration's key, whichever device carries it).
    private var calibrationID: String?

    /// The LiDAR device set to deliver depth: the largest depth format of a photo format that has one.
    private static func prepareDepth(_ d: AVCaptureDevice) -> Bool {
        let fmt = d.formats.filter { !$0.supportedDepthDataFormats.isEmpty }
            .max { a, b in
                let da = CMVideoFormatDescriptionGetDimensions(a.formatDescription), db = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
                return Int(da.width) * Int(da.height) < Int(db.width) * Int(db.height)
            }
        guard let f = fmt else { return false }
        let depth = f.supportedDepthDataFormats.filter {
            let t = CMFormatDescriptionGetMediaSubType($0.formatDescription)
            return t == kCVPixelFormatType_DepthFloat32 || t == kCVPixelFormatType_DepthFloat16
        }.max { CMVideoFormatDescriptionGetDimensions($0.formatDescription).width < CMVideoFormatDescriptionGetDimensions($1.formatDescription).width }
        guard (try? d.lockForConfiguration()) != nil else { return false }
        d.activeFormat = f
        if let dp = depth { d.activeDepthDataFormat = dp }
        d.unlockForConfiguration()
        return depth != nil
    }

    /// After the RAW and its burst: the depth written beside the negative, a follow-up frame taken
    /// for it first when the RAW came from the plain wide camera; then the shot is done.
    private func finishDepth(_ c: Capture, raw16: URL) {
        let base = raw16.deletingPathExtension()
        func done() { c.done(.success(raw16)) }
        if let d = c.depth {
            Self.writeDepth(d, orientation: c.orientation, base: base, how: "one shot"); done(); return
        }
        guard lidarMode == .followUp, let ld = lidarDevice, let physical = device else {
            if lidarMode == .oneShot { Diagnostics.note("\(c.name): one-shot mode but no depth came with the photo") }
            done(); return
        }
        queue.async { [self] in
            let t0 = Date()
            // the LiDAR device in, a depth frame, the wide camera back
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            guard Self.prepareDepth(ld), let input = try? AVCaptureDeviceInput(device: ld), session.canAddInput(input) else {
                if let back = try? AVCaptureDeviceInput(device: physical), session.canAddInput(back) { session.addInput(back) }
                session.commitConfiguration()
                Diagnostics.note("\(c.name): LiDAR follow-up: the LiDAR device couldn't be mounted"); done(); return
            }
            session.addInput(input)
            _ = Self.prepareDepth(ld)
            photo.isDepthDataDeliveryEnabled = photo.isDepthDataDeliverySupported
            session.commitConfiguration()
            guard photo.isDepthDataDeliveryEnabled else {
                Diagnostics.note("\(c.name): LiDAR follow-up: no depth delivery"); restore(physical); done(); return
            }
            let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
            settings.isDepthDataDeliveryEnabled = true
            settings.embedsDepthDataInPhoto = false
            depthShots[settings.uniqueID] = c
            depthDone[settings.uniqueID] = { [weak self] c in
                guard let self else { return }
                if let d = c.depth {
                    Self.writeDepth(d, orientation: c.orientation, base: base,
                                    how: String(format: "follow-up frame %.2f s after", Date().timeIntervalSince(t0)))
                } else { Diagnostics.note("\(c.name): LiDAR follow-up frame came without depth") }
                self.restore(physical)
                done()
            }
            photo.capturePhoto(with: settings, delegate: self)
        }
    }
    private func restore(_ physical: AVCaptureDevice) {
        queue.async { [self] in
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            if let input = try? AVCaptureDeviceInput(device: physical), session.canAddInput(input) { session.addInput(input) }
            photo.isDepthDataDeliveryEnabled = false
            video.connection(with: .video)?.videoRotationAngle = 90
            session.commitConfiguration()
        }
    }

    /// LiDAR depth beside the negative: `<name>.lidar.f32` (metres, float32, upright as the RAW is,
    /// row 0 at the top) and `<name>.lidar.json` (size, accuracy, quality, how it was taken).
    static func writeDepth(_ d: AVDepthData, orientation: Int, base: URL, how: String) {
        let depth = d.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        let pb = depth.depthDataMap
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        guard let p = CVPixelBufferGetBaseAddress(pb) else { return }
        var src = [Float](repeating: 0, count: w * h)
        for y in 0..<h { memcpy(&src[y * w], p + y * row, w * 4) }
        // turned upright by the hold, clockwise, as the RAW is
        let (uw, uh) = orientation % 180 == 90 ? (h, w) : (w, h)
        var up = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w {
            let (ux, uy): (Int, Int)
            switch orientation % 360 {
            case 90: (ux, uy) = (h - 1 - y, x)
            case 180: (ux, uy) = (w - 1 - x, h - 1 - y)
            case 270: (ux, uy) = (y, w - 1 - x)
            default: (ux, uy) = (x, y)
            }
            up[uy * uw + ux] = src[y * w + x]
        } }
        let valid = up.filter { $0.isFinite && $0 > 0.05 }.sorted()
        func pct(_ q: Double) -> Float { valid.isEmpty ? 0 : valid[min(Int(Double(valid.count) * q), valid.count - 1)] }
        let accuracy = d.depthDataAccuracy == .absolute ? "absolute" : "relative"
        let quality = d.depthDataQuality == .high ? "high" : "low"
        let meta: [String: Any] = ["width": uw, "height": uh, "accuracy": accuracy, "quality": quality, "how": how,
                                   "filtered": d.isDepthDataFiltered, "near": pct(0.02), "median": pct(0.5), "far": pct(0.98),
                                   "valid": valid.count, "total": up.count]
        let data = up.withUnsafeBytes { Data($0) }
        try? data.write(to: base.appendingPathExtension("lidar.f32"))
        try? JSONSerialization.data(withJSONObject: meta).write(to: base.appendingPathExtension("lidar.json"))
        Diagnostics.note(String(format: "%@: LiDAR depth %dx%d (%@, %@ quality, %@), %d of %d valid, near %.2f m, median %.2f m, far %.2f m",
                                base.lastPathComponent, uw, uh, accuracy, quality, how, valid.count, up.count, pct(0.02), pct(0.5), pct(0.98)))
    }

    /// Gravity's word on the hold, live from the moment a camera mounts (UIDevice says nothing
    /// for the first moments after launch, nor on a stand or lying flat).
    private var rotation: AVCaptureDevice.RotationCoordinator?

    /// The clockwise turn that makes the back camera's frame upright, as gravity has it now.
    var heldAngle: Int? {
        guard let a = rotation?.videoRotationAngleForHorizonLevelCapture else { return nil }
        return (Int(a.rounded()) % 360 + 360) % 360
    }

    /// One shot in progress: the RAW and the processed photo arrive separately.
    private final class Capture {
        let dir: URL, name: String, orientation: Int
        /// The lens's crop of this camera: a long lens (crop >= srCrop) takes a longer burst, kept for super-resolution.
        var crop: Float = 0
        let done: (Result<URL, Error>) -> Void
        var raw: AVCapturePhoto?, processed: AVCapturePhoto?
        var extras: [[UInt16]] = []           // the burst's further RAW frames (Android 0.1.7)
        var raw16: URL?
        var depth: AVDepthData?               // LiDAR depth, delivered with the photo (one shot) or after it
        init(dir: URL, name: String, orientation: Int, done: @escaping (Result<URL, Error>) -> Void) {
            self.dir = dir; self.name = name; self.orientation = orientation; self.done = done
        }
    }

    func start() async {
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            await MainActor.run { status = "camera access is off (Settings › Vintage Snap)" }; return
        }
        // every physical back camera (Android 0.1.2's lesson: keep discovery complete)
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera],
                                                     mediaType: .video, position: .back).devices
        devices = Dictionary(uniqueKeysWithValues: found.map { ($0.uniqueID, $0) })
        let cams = found.map(Self.describe)
        // a LiDAR phone (the Pro models): the wide camera with the LiDAR scanner, as one device
        lidarDevice = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInLiDARDepthCamera], mediaType: .video, position: .back).devices.first
        let lidar = lidarDevice != nil
        await MainActor.run { hasLiDAR = lidar }
        // the probe for Android 0.1.25's question: how large a photo (and RAW) each camera offers
        for d in found {
            let sizes = Set(d.formats.flatMap { $0.supportedMaxPhotoDimensions.map { "\($0.width)x\($0.height)" } }).sorted()
            Diagnostics.note("\(Self.describe(d).name): photo sizes " + sizes.joined(separator: ", "))
        }
        Diagnostics.note("cameras: " + cams.map { String(format: "%@ %.1f mm", $0.name, $0.f36) }.joined(separator: ", ")
                         + " · LiDAR: " + (lidarDevice.map { "yes (\($0.localizedName))" } ?? "no"))
        CVMetalTextureCacheCreate(nil, nil, GPU.shared.device, nil, &textureCache)
        await MainActor.run { cameras = cams; status = cams.isEmpty ? "no camera" : "" }
    }

    /// Switch to the camera that frames this lens, cropped as `framing` says.
    func mount(_ framing: Framing?) {
        guard let fr = framing, let physical = devices[fr.camera.id] else { return }
        crop = fr.crop
        queue.async { [self] in
            calibrationID = fr.camera.id
            session.beginConfiguration()
            session.sessionPreset = .photo
            session.inputs.forEach(session.removeInput)
            // the wide camera on a LiDAR phone: through the LiDAR depth camera when it can (see lidarMode)
            var dev = physical
            if physical.deviceType == .builtInWideAngleCamera, lidarEnabled, let ld = lidarDevice, Self.prepareDepth(ld),
               let input = try? AVCaptureDeviceInput(device: ld), session.canAddInput(input) {
                session.addInput(input); dev = ld
                _ = Self.prepareDepth(ld)          // again: adding the input applied the preset's format
            } else if let input = try? AVCaptureDeviceInput(device: physical), session.canAddInput(input) { session.addInput(input) }
            if !session.outputs.contains(video), session.canAddOutput(video) {
                video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                video.alwaysDiscardsLateVideoFrames = true
                video.setSampleBufferDelegate(self, queue: queue)
                session.addOutput(video)
            }
            if !session.outputs.contains(photo), session.canAddOutput(photo) { session.addOutput(photo) }
            photo.maxPhotoQualityPrioritization = .quality
            video.connection(with: .video)?.videoRotationAngle = 90       // portrait frames, as the body is held
            // LiDAR: one shot when the LiDAR device gives RAW and depth together; else the RAW from the
            // plain wide camera and a depth-only frame from the LiDAR device straight after
            var mode = LidarMode.none
            if dev === lidarDevice {
                photo.isDepthDataDeliveryEnabled = photo.isDepthDataDeliverySupported
                let rawOK = photo.availableRawPhotoPixelFormatTypes.contains { !AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
                if photo.isDepthDataDeliveryEnabled && rawOK { mode = .oneShot }
                else {
                    // no RAW (or no depth) through it: back to the plain wide camera for the RAW
                    session.inputs.forEach(session.removeInput)
                    if let input = try? AVCaptureDeviceInput(device: physical), session.canAddInput(input) { session.addInput(input) }
                    photo.isDepthDataDeliveryEnabled = false
                    dev = physical
                    mode = .followUp
                }
                Diagnostics.note("mount wide with LiDAR: depth delivery \(photo.isDepthDataDeliverySupported ? "supported" : "not supported"), RAW through the LiDAR device \(rawOK ? "yes" : "no") -> \(mode)")
            } else {
                photo.isDepthDataDeliveryEnabled = false
            }
            lidarMode = mode
            let shownMode = mode
            DispatchQueue.main.async { self.lidarLive = shownMode != .none }
            device = dev
            session.commitConfiguration()
            // what RAW this camera gives here: Bayer or ProRAW, at what size (the probe, as above)
            let raws = photo.availableRawPhotoPixelFormatTypes.map { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) ? "ProRAW" : "Bayer" }
            let biggest = dev.activeFormat.supportedMaxPhotoDimensions.max { $0.width * $0.height < $1.width * $1.height }
            Diagnostics.note("mounted \(Self.describe(physical).name): RAW " + (raws.isEmpty ? "none" : raws.joined(separator: "+"))
                             + (biggest.map { ", largest photo \($0.width)x\($0.height)" } ?? "")
                             + ", ProRAW supported: \(photo.isAppleProRAWSupported)")
            DispatchQueue.main.async { self.rotation = AVCaptureDevice.RotationCoordinator(device: dev, previewLayer: nil) }
            if !session.isRunning { session.startRunning() }
        }
    }

    /// The app went to the background: let the camera go (iOS interrupts it anyway); no error shown.
    func pause() { queue.async { [self] in if session.isRunning { session.stopRunning() } } }
    /// Back in front: the camera again.
    func resume() { queue.async { [self] in if !session.isRunning && !session.inputs.isEmpty { session.startRunning() } } }

    private var wantFocusM: Float?
    private var focusQueued = false

    /// Lock the lens at a distance (the focus ring). iOS gives no calibrated focus distance:
    /// lensPosition runs 0 (far) to 1 (nearest), close to linear in dioptres, so the ring's
    /// dioptres over the camera's closest focus (1 / minimumFocusDistance) set it. Only the
    /// latest of a turning ring's values is sent.
    func setFocus(metres m: Float) {
        wantFocusM = m
        if focusQueued { return }
        focusQueued = true
        // on the camera queue, after any mount still in flight (the device is set there)
        queue.async { [self] in
            focusQueued = false
            guard let m = wantFocusM, let dev = device, dev.isLockingFocusWithCustomLensPositionSupported else { return }
            // the camera's calibration when it has one, else the straight-line guess
            let cal = FocusCalibration.load(calibrationID ?? dev.uniqueID)
            let pos = cal.lens(dioptres: m.isInfinite ? 0 : 1 / m) ?? Self.lensPosition(forMetres: m, dev)
            guard (try? dev.lockForConfiguration()) != nil else { return }
            focusBusy = true
            dev.setFocusModeLocked(lensPosition: pos) { [weak self] _ in self?.queue.async { self?.focusBusy = false } }
            dev.unlockForConfiguration()
        }
    }

    private var focusBusy = false
    private var focusWaits = 0

    /// The camera's closest focus, metres (minimumFocusDistance is in mm; -1 when unknown).
    static func nearM(_ dev: AVCaptureDevice) -> Float { dev.minimumFocusDistance > 0 ? Float(dev.minimumFocusDistance) / 1000 : 0.1 }
    /// Ring distance to lensPosition (0 far, 1 nearest), taken as linear in dioptres.
    static func lensPosition(forMetres m: Float, _ dev: AVCaptureDevice) -> Float {
        min(max(m.isInfinite ? 0 : nearM(dev) / m, 0), 1)
    }
    /// The lens's focus distance as dioptres, from the camera's calibration (nil: not calibrated).
    var focusDioptres: Float? {
        guard let dev = device, dev.lensPosition >= 0 else { return nil }
        return FocusCalibration.load(calibrationID ?? dev.uniqueID).dioptres(lens: dev.lensPosition)
    }

    /// The mounted camera's id (its calibration's key).
    var cameraID: String? { calibrationID ?? device?.uniqueID }

    /// Whether a camera can focus at all (the iPhone 13's ultra-wide is fixed-focus).
    func focusable(_ id: String) -> Bool {
        devices[id].map { $0.isLockingFocusWithCustomLensPositionSupported && $0.isFocusModeSupported(.autoFocus) } ?? false
    }

    /// The lens position once the lens has come to rest (autofocus done, the position unchanged
    /// for 1.2 s), up to `timeout` seconds; nil if it never settles.
    func settledLensPosition(timeout: Double = 8) async -> Float? {
        guard let dev = device else { return nil }
        let start = Date()
        var last: Float = -1, since = Date()
        while Date().timeIntervalSince(start) < timeout {
            let p = dev.lensPosition
            if dev.isAdjustingFocus || abs(p - last) > 0.002 { last = p; since = Date() }
            else if Date().timeIntervalSince(since) >= 1.2 { return p }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    /// The rangefinder sweep (Android Rig.sweep): autofocus at each point (fractions of the lens's
    /// field) and read the calibrated distance there; then the focus as it was (the ring's lock, or
    /// the tapped subject). Points the autofocus can't settle on within ~0.8 s are skipped.
    func sweep(_ points: [(Float, Float)], ringM: Float?, tap: (Float, Float)) async -> [FocusSample] {
        guard let id = cameraID, FocusCalibration.load(id).isCalibrated else { return [] }
        var out: [FocusSample] = []
        for (fx, fy) in points {
            focus(atFieldX: fx, y: fy)
            try? await Task.sleep(nanoseconds: 120_000_000)          // the autofocus starts
            var waited = 0.12
            while device?.isAdjustingFocus == true && waited < 0.8 { try? await Task.sleep(nanoseconds: 30_000_000); waited += 0.03 }
            if device?.isAdjustingFocus == false, let d = focusDioptres { out.append(FocusSample(fx: fx, fy: fy, dioptres: d)) }
        }
        if let m = ringM { setFocus(metres: m) } else { focus(atFieldX: tap.0, y: tap.1) }
        Diagnostics.note("sweep: \(out.count)/\(points.count) locked: " + out.map { String(format: "(%.2f,%.2f %.2f m)", $0.fx, $0.fy, 1 / max($0.dioptres, 1e-3)) }.joined(separator: ", "))
        return out
    }

    /// The hero frame's exposure (seconds x ISO / f-number squared), for the light map's ratio.
    private var heroExposure: Double?
    static func exposure(_ d: AVCaptureDevice) -> Double {
        let n = Double(d.lensAperture)
        return CMTimeGetSeconds(d.exposureDuration) * Double(d.iso) / max(n * n, 0.1)
    }

    /// The ultra-wide's view just after the shot, while the camera is still held as it was (Android
    /// Rig.grabLightMap): the lights beyond the picture, for its flare. The ultra-wide is mounted for
    /// a moment (its exposure let settle), a live frame taken, turned upright as the shot is and
    /// saved as `<name>.uw.jpg` with `<name>.uw.json` (its 36 mm-side focal length and both
    /// cameras' exposures); then the shot's camera again. Only when the ultra-wide is clearly wider.
    func grabLightMap(name: String, dir: URL, hero: Framing, orientation: Int) async -> Bool {
        let cams = await MainActor.run { cameras }
        guard let uw = cams.min(by: { $0.f36 < $1.f36 }), uw.f36 < hero.camera.f36 * 0.8, let uwDev = devices[uw.id] else { return false }
        let t0 = Date()
        let heroExp = heroExposure
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                session.beginConfiguration()
                session.inputs.forEach(session.removeInput)
                if let input = try? AVCaptureDeviceInput(device: uwDev), session.canAddInput(input) { session.addInput(input) }
                photo.isDepthDataDeliveryEnabled = false
                video.connection(with: .video)?.videoRotationAngle = 90
                session.commitConfiguration()
                c.resume()
            }
        }
        try? await Task.sleep(nanoseconds: 550_000_000)              // its exposure settles
        var ok = false
        if let pic = live.picture(minWidth: 960) {
            // the live frames come turned for the body held upright (90): turn on to the shot's hold
            let extra = ((orientation - 90) % 360 + 360) % 360
            ok = Self.writeLightMap(pic, turn: extra, to: dir.appendingPathComponent(name + ".uw.jpg"))
            var meta: [String: Any] = ["f36": uw.f36, "orientation": 0]
            meta["exposure"] = Self.exposure(uwDev)
            if let h = heroExp { meta["heroExposure"] = h }
            try? JSONSerialization.data(withJSONObject: meta).write(to: dir.appendingPathComponent(name + ".uw.json"))
        }
        mount(hero)
        Diagnostics.note(String(format: "light map from the ultra-wide: %@ in %.0f ms", ok ? "saved" : "none", Date().timeIntervalSince(t0) * 1000))
        return ok
    }

    /// An 8-bit picture turned clockwise by `turn` degrees, as a JPEG.
    private static func writeLightMap(_ p: Picture8, turn: Int, to url: URL) -> Bool {
        var px = p.rgba
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let img = px.withUnsafeMutableBytes({ b in
            CGContext(data: b.baseAddress, width: p.width, height: p.height, bitsPerComponent: 8, bytesPerRow: p.width * 4, space: cs,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage() }) else { return false }
        var ci = CIImage(cgImage: img)
        if turn % 360 != 0 { ci = ci.oriented(turn == 90 ? .right : (turn == 180 ? .down : .left)) }
        guard let data = CIContext().jpegRepresentation(of: ci, colorSpace: cs, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.9]) else { return false }
        return (try? data.write(to: url)) != nil
    }

    /// Where the autofocus left the lens (0 far ... 1 near), for calibrating the ring later.
    var lensPosition: Float { device?.lensPosition ?? -1 }

    /// Focus (and meter) where the finder was tapped: fractions of the lens's field.
    func focus(atFieldX fx: Float, y fy: Float) {
        guard let dev = device else { return }
        // the field sits centred in the uncropped portrait frame
        let r = live.uvRect
        let px = r.x + fx * r.z, py = r.y + fy * r.w
        // portrait frame -> the sensor's landscape coordinates (rotated 90 degrees)
        let p = CGPoint(x: CGFloat(py), y: CGFloat(1 - px))
        queue.async {
            guard (try? dev.lockForConfiguration()) != nil else { return }
            self.wantFocusM = nil
            if dev.isFocusPointOfInterestSupported { dev.focusPointOfInterest = p; dev.focusMode = .autoFocus }
            if dev.isExposurePointOfInterestSupported { dev.exposurePointOfInterest = p; dev.exposureMode = .continuousAutoExposure }
            dev.unlockForConfiguration()
        }
    }

    /// Take a frame: a Bayer RAW and the processed photo, saved as `<dir>/<name>.*`; `done` gets the .raw16.
    func capture(dir: URL, name: String, orientation: Int = 90, crop: Float = 0, done: @escaping (Result<URL, Error>) -> Void) {
        // the lens still travelling to the ring's distance: let it arrive (at most half a second)
        if focusBusy, (focusWaits += 1, focusWaits).1 < 25 {
            queue.asyncAfter(deadline: .now() + 0.02) { [self] in DispatchQueue.main.async { self.capture(dir: dir, name: name, orientation: orientation, crop: crop, done: done) } }
            return
        }
        focusWaits = 0
        guard let rawType = photo.availableRawPhotoPixelFormatTypes.first(where: { !AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }) else {
            done(.failure(NSError(domain: "PhoneRig", code: 1, userInfo: [NSLocalizedDescriptionKey: "this camera gives no RAW"]))); return
        }
        let settings = AVCapturePhotoSettings(rawPixelFormatType: rawType, processedFormat: [AVVideoCodecKey: AVVideoCodecType.jpeg])
        if lidarMode == .oneShot && photo.isDepthDataDeliveryEnabled {
            settings.isDepthDataDeliveryEnabled = true
            settings.embedsDepthDataInPhoto = false
        }
        rawTypeInUse = rawType
        heroExposure = device.map(Self.exposure)
        let c = Capture(dir: dir, name: name, orientation: orientation, done: done)
        c.crop = crop
        queue.async { [self] in
            // the processed photo turned as the phone is held (its EXIF); the RAW is turned in the develop
            photo.connection(with: .video)?.videoRotationAngle = 0
            pending[settings.uniqueID] = c
            photo.capturePhoto(with: settings, delegate: self)
        }
    }

    private static func describe(_ d: AVCaptureDevice) -> PhoneCamera {
        // videoFieldOfView is across the sensor's long side, degrees
        let fov = Float(d.activeFormat.videoFieldOfView) * .pi / 180
        let dims = d.activeFormat.supportedMaxPhotoDimensions.max { $0.width * $0.height < $1.width * $1.height }
        let name = d.deviceType == .builtInUltraWideCamera ? "ultra-wide" : (d.deviceType == .builtInTelephotoCamera ? "telephoto" : "wide")
        let long = Int(max(dims?.width ?? 4032, dims?.height ?? 3024)), short = Int(min(dims?.width ?? 4032, dims?.height ?? 3024))
        return PhoneCamera(id: d.uniqueID, name: name, f36: 18 / tan(fov / 2), longPx: long, shortPx: short)
    }

    /// The camera's focal length over its sensor's long side (for Metric3D), from its field of view.
    func focalOverLong(_ cam: PhoneCamera) -> Float { cam.f36 / 36 }
}

extension PhoneRig: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sb), let cache = textureCache else { return }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        var cvTex: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, .bgra8Unorm, w, h, 0, &cvTex)
        guard let src = cvTex.flatMap(CVMetalTextureGetTexture) else { return }
        // a mipmapped copy: the eyepiece's bloom and the tilt preview blur through the mips
        let gpu = GPU.shared
        if live.texture?.width != w || live.texture?.height != h {
            live.texture = gpu.texture(w, h, .bgra8Unorm, mips: true, usage: [.shaderRead, .shaderWrite])
        }
        guard let dst = live.texture, let cb = gpu.queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return }
        blit.copy(from: src, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: dst, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        blit.generateMipmaps(for: dst)
        blit.endEncoding(); cb.commit()
        // the lens's 2:3 field by the buffer's own size (Android 0.1.18: the ultra-wide's preview isn't
        // 4:3), and never wider than the buffer: a 16:9 preview's field fits its short side instead
        var r = Developer.cropRect(w, h, crop)
        if r.w > w || r.h > h {
            let k = min(Float(w) / Float(r.w), Float(h) / Float(r.h))
            let cw = Int(Float(r.w) * k), ch = Int(Float(r.h) * k)
            r = ((w - cw) / 2, (h - ch) / 2, cw, ch)
        }
        live.uvRect = SIMD4(Float(r.x) / Float(w), Float(r.y) / Float(h), Float(r.w) / Float(w), Float(r.h) / Float(h))
        // the meter: EV at ISO 100 from what the auto-exposure chose
        if let d = device {
            let n = d.lensAperture, t = Float(CMTimeGetSeconds(d.exposureDuration)), iso = d.iso
            if t > 0, iso > 0 {
                let ev = log2(n * n / t) - log2(iso / 100)
                // eased; published only on a change over 0.05 stop (each one redraws the body)
                evSmooth = evSmooth.map { $0 + (ev - $0) * 0.15 } ?? ev
                if let s = evSmooth, abs(s - evShown) > 0.05 { evShown = s; Task { @MainActor in self.sceneEV = s } }
            }
        }
    }
}

extension PhoneRig: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto p: AVCapturePhoto, error: Error?) {
        if let c = bursts[p.resolvedSettings.uniqueID] {
            // a frame of the burst: copied off as it arrives
            if p.isRawPhoto, let pb = p.pixelBuffer { c.extras.append(Self.photosites(pb)) }
            return
        }
        if let c = depthShots[p.resolvedSettings.uniqueID] { c.depth = p.depthData; return }
        guard let c = pending[p.resolvedSettings.uniqueID] else { return }
        if p.isRawPhoto { c.raw = p } else { c.processed = p }
        if c.depth == nil, let d = p.depthData { c.depth = d }
    }

    /// A Bayer pixel buffer's photosites, packed row after row.
    static func photosites(_ pb: CVPixelBuffer) -> [UInt16] {
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return [] }
        var out = [UInt16](repeating: 0, count: w * h)
        out.withUnsafeMutableBytes { dst in for y in 0..<h { memcpy(dst.baseAddress! + y * w * 2, base + y * row, w * 2) } }
        return out
    }

    /// A lens cropping the camera this much or more: its print merged at super-resolution (Android 0.1.25).
    static let srCrop: Float = 1.4
    static let burstExtra = 3, burstSRExtra = 5

    /// More RAW frames at the same exposure (three; five for a long lens's super-resolution, in as
    /// many brackets as the camera allows), merged into the negative (RawMerge) in the background
    /// while the shot finishes; the developer waits for it (RawMerge.wait).
    private func burst(after c: Capture, rawType: OSType) {
        let superRes = c.crop >= Self.srCrop
        let want = superRes ? Self.burstSRExtra : Self.burstExtra
        let n = min(want - c.extras.count, photo.maxBracketedCapturePhotoCount)
        guard n > 0, let raw16 = c.raw16 else { c.done(c.raw16.map { .success($0) } ?? .failure(NSError(domain: "PhoneRig", code: 4))); return }
        let each = (0..<n).map { _ in AVCaptureAutoExposureBracketedStillImageSettings.autoExposureSettings(exposureTargetBias: 0) }
        let settings = AVCapturePhotoBracketSettings(rawPixelFormatType: rawType, processedFormat: nil, bracketedSettings: each)
        let start = c.extras.count
        bursts[settings.uniqueID] = c
        burstDone[settings.uniqueID] = { [weak self] in
            guard let self else { return }
            let w = CVPixelBufferGetWidth(c.raw!.pixelBuffer!), h = CVPixelBufferGetHeight(c.raw!.pixelBuffer!)
            // the camera brackets only so many at once: another bracket for the rest (a gained frame each time)
            if c.extras.count < want && c.extras.count > start {
                self.queue.async { self.burst(after: c, rawType: rawType) }
                return
            }
            let extras = c.extras.filter { $0.count == w * h }
            c.extras = []
            RawMerge.background(raw16: raw16) {
                do { try RawMerge.merge(raw16: raw16, extras: extras, w: w, h: h, saveBurst: superRes) } catch { print("[raw merge] failed: \(error)") }
            }
            self.finishDepth(c, raw16: raw16)
        }
        photo.capturePhoto(with: settings, delegate: self)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor rs: AVCaptureResolvedPhotoSettings, error: Error?) {
        if let c = depthShots.removeValue(forKey: rs.uniqueID) {
            if let e = error { Diagnostics.note("LiDAR follow-up frame failed: \(e.localizedDescription)") }
            let next = depthDone.removeValue(forKey: rs.uniqueID)
            queue.async { next?(c) }
            return
        }
        if bursts.removeValue(forKey: rs.uniqueID) != nil {
            let finish = burstDone.removeValue(forKey: rs.uniqueID)
            DispatchQueue.global(qos: .userInitiated).async { finish?() }
            return
        }
        guard let c = pending.removeValue(forKey: rs.uniqueID) else { return }
        if let e = error { c.done(.failure(e)); return }
        do {
            guard let raw = c.raw, let processed = c.processed, let dng = raw.fileDataRepresentation(),
                  let jpg = processed.fileDataRepresentation(), let pb = raw.pixelBuffer else {
                throw NSError(domain: "PhoneRig", code: 2, userInfo: [NSLocalizedDescriptionKey: "the camera gave no RAW and photo"])
            }
            let base = c.dir.appendingPathComponent(c.name)
            try FileManager.default.createDirectory(at: c.dir, withIntermediateDirectories: true)
            try Self.writeUpright(jpg, orientation: c.orientation, to: base.appendingPathExtension("jpg"))
            try dng.write(to: base.appendingPathExtension("dng"))
            let raw16 = base.appendingPathExtension("raw16")
            try Self.writeNegative(pb, dng: dng, orientation: c.orientation, raw16: raw16)
            Diagnostics.note("\(c.name): RAW \(CVPixelBufferGetWidth(pb))x\(CVPixelBufferGetHeight(pb))")
            // the burst's further frames (the DNG stays the single first frame)
            c.raw16 = raw16
            burst(after: c, rawType: rawTypeInUse)
        } catch { c.done(.failure(error)) }
    }

    /// The processed photo turned upright by the same angle as the RAW (clockwise degrees), its
    /// pixels rotated rather than tagged, so the photo (depth, crop) and the RAW can't disagree.
    static func writeUpright(_ jpg: Data, orientation: Int, to url: URL) throws {
        guard orientation % 360 != 0, let img = CIImage(data: jpg, options: [.applyOrientationProperty: false]) else { try jpg.write(to: url); return }
        // CIImage orientation: .right turns the picture 90 degrees clockwise for viewing
        let o: CGImagePropertyOrientation = orientation == 90 ? .right : (orientation == 180 ? .down : .left)
        let turned = img.oriented(o)
        let ctx = CIContext()
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let data = ctx.jpegRepresentation(of: turned, colorSpace: cs, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.95]) else {
            try jpg.write(to: url); return
        }
        try data.write(to: url)
    }

    /// The Bayer plane as packed 16-bit and the metadata the developer needs, as the Android app
    /// writes them (camera/RawNegative.kt), from the RAW's own DNG tags.
    static func writeNegative(_ pb: CVPixelBuffer, dng: Data, orientation: Int, raw16: URL) throws {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        guard let base = CVPixelBufferGetBaseAddress(pb) else { throw NSError(domain: "PhoneRig", code: 3) }
        var packed = Data(count: w * h * 2)
        packed.withUnsafeMutableBytes { dst in
            for y in 0..<h { memcpy(dst.baseAddress! + y * w * 2, base + y * row, w * 2) }
        }
        try packed.write(to: raw16)
        let cfa: Int
        switch CVPixelBufferGetPixelFormatType(pb) {
        case kCVPixelFormatType_14Bayer_GRBG: cfa = 1
        case kCVPixelFormatType_14Bayer_GBRG: cfa = 2
        case kCVPixelFormatType_14Bayer_BGGR: cfa = 3
        default: cfa = 0
        }
        var meta: [String: Any] = ["width": w, "height": h, "orientation": orientation, "cfa": cfa]
        if let src = CGImageSourceCreateWithData(dng as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let d = props[kCGImagePropertyDNGDictionary] as? [CFString: Any] {
            func nums(_ k: CFString) -> [Double]? {
                if let a = d[k] as? [NSNumber] { return a.map(\.doubleValue) }
                if let n = d[k] as? NSNumber { return [n.doubleValue] }
                return nil
            }
            // The DNG's levels are for its own bit depth (12-bit on the iPhone 13: white 4095), while
            // the 14-bit Bayer buffer holds the same light at 4x: scale the levels to the buffer.
            let dngWhite = nums(kCGImagePropertyDNGWhiteLevel)?.first ?? 16383
            let bufferBits: Double = 14
            let scale = dngWhite > 0 && dngWhite < pow(2, bufferBits) - 1 ? (pow(2, bufferBits) / (dngWhite + 1)).rounded() : 1
            if let b = nums(kCGImagePropertyDNGBlackLevel) { meta["black"] = (b.count >= 4 ? Array(b.prefix(4)) : Array(repeating: b[0], count: 4)).map { $0 * scale } }
            meta["white"] = min((dngWhite + 1) * scale - 1, pow(2, bufferBits) - 1)
            meta["levelScale"] = scale
            if let n = nums(kCGImagePropertyDNGAsShotNeutral) { meta["neutral"] = n }
            if let m = nums(kCGImagePropertyDNGColorMatrix1) { meta["cm1"] = m }
            if let m = nums(kCGImagePropertyDNGColorMatrix2) { meta["cm2"] = m }
            if let m = nums(kCGImagePropertyDNGForwardMatrix1) { meta["fm1"] = m }
            if let m = nums(kCGImagePropertyDNGForwardMatrix2) { meta["fm2"] = m }
            if let i = nums(kCGImagePropertyDNGCalibrationIlluminant1)?.first { meta["illum1"] = Int(i) }
            if let i = nums(kCGImagePropertyDNGCalibrationIlluminant2)?.first { meta["illum2"] = Int(i) }
        }
        // (lens shading: Apple's DNG carries it as an opcode gain map, not read yet: to check on the phone)
        try JSONSerialization.data(withJSONObject: meta).write(to: raw16.deletingPathExtension().appendingPathExtension("rawmeta.json"))
    }
}
#endif
