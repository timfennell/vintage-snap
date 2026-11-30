import Foundation
import Metal

/// One development (Android engine/Developer.kt DevelopJob, for what the test roll has).
struct DevelopJob {
    let jpeg: URL
    let raw16: URL?
    var focusX: Float = 0.5, focusY: Float = 0.5
    let lens: Lens
    var fNumber: Float
    /// The lens's crop of the camera's frame (lens focal / camera's 36 mm-side focal); 0 = whole frame.
    var crop: Float
    /// The camera's focal length over its sensor's long side (the Nothing main camera: 5.56 / 8.19 mm).
    var focalOverLong: Float
    /// The camera's own focus distance for this frame, dioptres (nil: unknown, as on the test roll).
    var cameraFocusD: Float? = nil
    /// The camera's own lens was set by the ring (the phone): its deep focus says nothing about
    /// which depth the ring means, so the scene's scale comes from the measurements alone and
    /// the ring only places the plane of focus in it.
    var ringDrivesLens = false
    /// The rangefinder sweep's readings (fractions of the lens's field, dioptres): they pin the scale.
    var focusSamples: [FocusSample] = []
    /// The focus ring set by hand, metres (nil: autofocus on the focus point).
    var focusM: Float? = nil
    var samples = 256
    /// Stops over (+) or under (-) by the meter and the shutter (Android Body.exposureStops).
    var exposureStops: Float = 0
    /// A tilt lens's tilt (degrees, across and up) and a shift lens's shift (mm, across and up).
    var tiltDeg = SIMD2<Float>(0, 0)
    var shiftMM = SIMD2<Float>(0, 0)
    var stock: FilmStock = filmStocks[0]
    var push = 0
    var reciprocity: Float = 0
    var filter: LensFilter = lensFilters[0]
    /// ML upres after stacking (Android 0.1.26, UpresML): 0 off, 2 or 4 times the camera's crop.
    var upres = 0
}

struct DevelopResult {
    let print: MTLTexture             // the print: the film's look, display-referred
    let linear: MTLTexture            // the relensed picture, scene-linear, before the film (the DNG's)
    let gathered: MTLTexture          // right after the gather (for checks against Android)
    let disp: MTLTexture?             // its full-resolution disparity
    let scale: DepthScale
    let exposure: Float
    let focusD: Float
    let lights: [LightSource]
    let timings: [(String, Double)]
    let size: (Int, Int)
}

/// Develops a frame as Android's Developer does: the lens's 3:2 crop of the camera's frame
/// (developed up to 2x larger for 50-70 mm crops), depth on that crop, the scene's scale,
/// the RAW over the same crop at the JPEG's exposure, then the lens engine.
final class Developer {
    static let printLongMin: Float = 3456
    /// The print's long side at most with ML upres (Android 6144, so the lens and film passes still
    /// fit the GPU); a phone with under 6 GB is held to 4608 (the lens engine's textures at 6144 px
    /// would come near the memory iOS gives an app).
    static var upresPrintMax: Float { ProcessInfo.processInfo.physicalMemory < 6_000_000_000 ? 4608 : 6144 }

    private var depth: DepthModel?
    private var metric: MetricDepthModel?
    let engine = LensEngine()
    /// The last RAW developed (for checks against the Android app's).
    private(set) var lastRaw: MTLTexture?
    /// The last development's source was merged at super-resolution from its burst.
    private(set) var lastSuperRes = false
    /// ... and enlarged by the ML upres.
    private(set) var lastUpres = false


    func develop(_ job: DevelopJob) throws -> DevelopResult {
        var t: [(String, Double)] = []
        var t0 = Date()
        func lap(_ name: String) {
            t.append((name, Date().timeIntervalSince(t0) * 1000)); print("[develop] \(name) \(Int(t.last!.1)) ms"); t0 = Date()
        }

        guard let full = Picture8.load(job.jpeg) else { throw NSError(domain: "Developer", code: 1) }
        let crop = Self.cropRect(full.width, full.height, job.crop)
        let cropped = job.crop > 0 ? full.cropped(crop.x, crop.y, crop.w, crop.h) : full
        // With ML upres the print is that many times the crop: the source enlarged by the model, then developed.
        let nativeLong = Float(max(cropped.width, cropped.height))
        let upresOn = job.upres > 0 && UpresML.available
        let up = upresOn ? max(min(Self.upresPrintMax, nativeLong * Float(job.upres)) / nativeLong, 1)
            : (job.crop > 0 ? min(max(Self.printLongMin / nativeLong, 1), 2) : 1)
        let photo = up > 1.01 ? cropped.scaled(Int(Float(cropped.width) * up), Int(Float(cropped.height) * up)) : cropped
        let focalOverLong = job.focalOverLong * (job.crop > 0 ? job.crop : 1)
        lap("decode")
        if depth == nil { depth = try DepthModel() }
        var (dm, seen) = try depth!.estimate(photo); lap("depth")
        let w = photo.width, h = photo.height

        var src: MTLTexture, srcRect = SIMD4<Float>(0, 0, 1, 1), exposure: Float = 1, srcLinear = false
        var rawFull: MTLTexture?
        lastSuperRes = false
        if let raw16 = job.raw16 {
            RawMerge.wait(for: raw16)                     // the burst merged in the background
            let neg = try RawNegative.load(raw16: raw16)
            let rp = RawDeveloper.develop(neg)
            src = rp; srcLinear = true; lastRaw = rp; rawFull = rp
            srcRect = SIMD4(Float(crop.x) / Float(full.width), Float(crop.y) / Float(full.height),
                            Float(crop.w) / Float(full.width), Float(crop.h) / Float(full.height))
            exposure = Self.matchExposure(rp, jpegCrop: photo, rect: srcRect)
            lap("raw")
            // A lens cropping the camera a lot: the print merged at super-resolution from the burst
            // (Android 0.1.25: true detail from the hand's tremor between frames, not an enlargement),
            // over the crop and a margin round it (the lens's warp reaches a little outside).
            if job.crop > 0, let bj = RawSuperRes.burstJSON(for: raw16) {
                let c = srcRect
                let mx = c.z * 0.04, my = c.w * 0.04
                let ex0 = max(0, c.x - mx), ey0 = max(0, c.y - my)
                let ex1 = min(1, c.x + c.z + mx), ey1 = min(1, c.y + c.w + my)
                let rect = SIMD4<Float>(ex0, ey0, ex1 - ex0, ey1 - ey0)
                let sw = Int(Float(w) * rect.z / c.z), sh = Int(Float(h) * rect.w / c.w)
                let merged = RawMerge.mergedFrames(raw16)
                if let sr = RawSuperRes.develop(burstJSON: bj, negative: neg, mergedFrames: merged, rect: rect, outW: sw, outH: sh, crop: job.crop) {
                    src = sr; lastSuperRes = true
                    srcRect = SIMD4((c.x - ex0) / rect.z, (c.y - ey0) / rect.w, c.z / rect.z, c.w / rect.w)
                    lap("super-res")
                } else { print("[develop] super-res failed: the single merged frame instead") }
            }
        } else {
            src = GPU.shared.texture(w, h, .rgba8Unorm, usage: .shaderRead)
            photo.rgba.withUnsafeBytes { p in src.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: p.baseAddress!, bytesPerRow: w * 4) }
        }
        // ML upres (Android 0.1.26): the stacked (or super-resolved) source at the camera's own detail,
        // enlarged by the model to the print's size; highlights the model's 8-bit input clipped come from the RAW.
        lastUpres = false
        if upresOn {
            do {
                src = try UpresML.run(src: src, srcRect: srcRect, linear: srcLinear, exposure: exposure,
                                      nativeW: max(cropped.width, 1), nativeH: max(cropped.height, 1), outW: w, outH: h)
                srcRect = SIMD4(0, 0, 1, 1); lastUpres = true
                lap("ML upres")
            } catch { print("[develop] ML upres failed: developed without it (\(error))") }
        }
        // Capture sharpening before the lens and the film (Android 0.1.25): a RAW source
        // (demosaiced, or merged at super-resolution) is soft; after ML upres only a touch.
        // The JPEG is sharpened already.
        if srcLinear {
            src = Sharpen.apply(src, amount: lastUpres ? 0.25 : (lastSuperRes ? 0.9 : 0.7))
            lap("sharpen")
        }
        // The scene's distances: LiDAR's when the phone has it (measured, in metres), else Metric3D's.
        let md: DepthMap
        if let raw16 = job.raw16, let lidar = Self.lidar(beside: raw16, cropX: Float(crop.x) / Float(full.width), cropY: Float(crop.y) / Float(full.height),
                                                       cropW: Float(crop.w) / Float(full.width), cropH: Float(crop.h) / Float(full.height)) {
            md = lidar; lap("lidar")
            lastDepthSource = "LiDAR"
        } else {
            if metric == nil { metric = try MetricDepthModel() }
            md = try metric!.estimate(photo, focalOverLong: focalOverLong); lap("metric")
            lastDepthSource = "Metric3D"
        }
        print(Self.metricReport(rel: dm, metric: md))
        // A parallax capture's own measured depth, when the frame has one: it makes the relative depth
        // metric and corrects it region by region (Android ArDepth), and gives the background plate.
        engine.plate = nil
        var arScale: DepthScale?
        if let raw16 = job.raw16, let ar = ArDepth.load(beside: raw16, photo: photo, fullW: full.width, fullH: full.height,
                                                         crop: (Float(crop.x), Float(crop.y), Float(crop.w), Float(crop.h)), focalOverLong: job.focalOverLong),
           let (cal, b, a) = ar.calibrate(dm) {
            dm = cal
            let dispA = max(a, 1 / 60 - b * (dm.data.min() ?? 0))
            arScale = DepthScale(dispA: dispA, dispB: b, fitA: a, fitB: b,
                                 log: String(format: "parallax: rel 1 at %.2f m, rel 0 at %.2f m (match %.2f)", 1 / max(dispA + b, 1e-3), 1 / max(dispA, 1e-3), ar.match))
            lastDepthSource = "parallax"
            if let pl = ar.plate(dm, dispA: dispA, dispB: b, photo: photo) {
                let t = GPU.shared.texture(dm.width, dm.height, .rgba32Float, usage: .shaderRead)
                pl.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, dm.width, dm.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: dm.width * 16) }
                engine.plate = t
            }
            lap("parallax")
        }
        let scale = arScale ?? DepthScale.solve(rel: dm, metric: md, focusX: job.focusX, focusY: job.focusY, cameraFocusD: job.cameraFocusD,
                                     focusM: job.focusM, seen: job.ringDrivesLens ? nil : seen, samples: job.focusSamples)
        let dTap = dm.medianAround(job.focusX, job.focusY)
        let subjectD = max(scale.dispA + scale.dispB * dTap, 0.02)
        // The ring at infinity means the scene's far end in focus (Android 0.1.8): the depth never puts
        // anything at true infinity (distant trees land at tens of metres), so focusing past them left
        // the background soft on a long lens. Focus on the farthest part of the scene instead.
        let farD: Float = { let s = dm.data.sorted(); return max(scale.dispA + scale.dispB * s[Int(Double(s.count) * 0.02)], 0) }()
        var focusD: Float = job.focusM.map { $0.isInfinite ? farD : 1 / $0 } ?? subjectD
        if job.focusM?.isInfinite == true { print(String(format: "[develop] ring at infinity: focus on the far end, %.1f m", 1 / max(farD, 1e-3))) }
        let tiltD = Movements.tiltDioptres(job.lens, job.tiltDeg)
        if job.focusM == nil {
            // on the subject: with a tilted plane, keep the tapped point (not the frame's centre) sharp
            let hd = hypot(Float(w) / 2, Float(h) / 2)
            let qx = (job.focusX * Float(w) - Float(w) / 2) / hd, qy = (job.focusY * Float(h) - Float(h) / 2) / hd
            focusD -= tiltD.x * qx + tiltD.y * qy
        }
        // The frame matches the lens: its own focal length over the frame's 36 mm long side.
        let vf = job.crop > 0 ? job.lens.focalMM / 36 : focalOverLong
        // the scene's key: the geometric mean of its brightness (bright spots don't drag it up), in the
        // working light the lights are measured in (the print's exposure included)
        let sm = photo.scaled(48, max(1, 48 * photo.height / photo.width))
        var logSum = 0.0
        for i in stride(from: 0, to: sm.rgba.count, by: 4) {
            func lin(_ c: UInt8) -> Double { let v = Double(c) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            logSum += log(0.2126 * lin(sm.rgba[i]) + 0.7152 * lin(sm.rgba[i + 1]) + 0.0722 * lin(sm.rgba[i + 2]) + 1e-4)
        }
        let sceneKey = Float(exp(logSum / Double(sm.width * sm.height))) * pow(2, job.exposureStops)
        var look = Look(lens: job.lens, fNumber: job.fNumber, dispA: scale.dispA, dispB: scale.dispB, focusD: focusD,
                        tiltD: tiltD, keystone: Movements.keystone(job.lens, job.shiftMM), viewFocal: vf, exposure: exposure * pow(2, job.exposureStops), samples: job.samples, levelBias: -1,
                        pointBoost: srcLinear ? 0 : 8, srcRect: srcRect, srcLinear: srcLinear,
                        stock: job.stock, push: job.push, reciprocity: job.reciprocity, filter: job.filter, flareGain: srcLinear ? 1 : 3, tiltDeg: job.tiltDeg)
        look.sceneKey = sceneKey
        // Lights over the whole camera frame, in the print's pixels (outside it: off the frame),
        // found at the RAW's matched exposure, then exposed as the picture is (the meter's stops).
        if let rf = rawFull {
            let sx = Float(full.width) / Float(rf.width), sy = Float(full.height) / Float(rf.height)
            let stopGain = pow(2, job.exposureStops)
            let k: Float = exposure * sx * sy * up * up * stopGain
            let cx = Float(crop.x), cy = Float(crop.y)
            engine.extraLights = Flare.find(in: rf, threshold: 0.9 / exposure).map { l -> LightSource in
                let x: Float = (l.x * sx - cx) * up
                let y: Float = (l.y * sy - cy) * up
                let px = Int(Float(l.pixels) * sx * sy * up * up)
                return LightSource(x: x, y: y, radius: l.radius * sx * up, energy: l.energy * k, blur: l.blur, pixels: px)
            }
        } else { engine.extraLights = nil }
        // The ultra-wide's view of the same moment (Android): lights beyond even the hero camera's frame.
        if let raw16 = job.raw16, let uw = Self.ultraWideLights(beside: raw16, lens: job.lens, printW: w, printH: h,
                                                                hero: (Float(-crop.x) * up, Float(-crop.y) * up, Float(full.width) * up, Float(full.height) * up),
                                                                gain: exposure * pow(2, job.exposureStops)) {
            engine.extraLights = (engine.extraLights ?? []) + uw
        }
        let out = engine.develop(src: src, dispLo: dm, guide: seen, w: w, h: h, look: look)
        lap("lens")
        return DevelopResult(print: out.print, linear: out.linear, gathered: out.gathered, disp: engine.lastDisp, scale: scale, exposure: exposure, focusD: focusD, lights: engine.lights,
                             timings: t + engine.timings.map { ("  " + $0.0, $0.1) }, size: (w, h))
    }

    /// The lights in a frame's ultra-wide light map (`<negative>.uw.jpg` + `.uw.json`), in the
    /// print's pixels: placed by angle (a direction sits at f x tan(angle) on the 36 mm scale, so the
    /// ultra-wide's positions scale by the lens's focal length over its own), their energy put in the
    /// hero's terms by the two exposures. Those inside the hero camera's own frame are left to it
    /// (`hero`: its frame in print pixels, x, y, w, h); those too far off to flare in are dropped.
    static func ultraWideLights(beside raw16: URL, lens: Lens, printW w: Int, printH h: Int,
                                hero: (Float, Float, Float, Float), gain: Float) -> [LightSource]? {
        let base = raw16.deletingPathExtension()
        guard let pic = Picture8.load(base.appendingPathExtension("uw.jpg")),
              let meta = (try? Data(contentsOf: base.appendingPathExtension("uw.json"))).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
              let f36 = (meta["f36"] as? NSNumber)?.floatValue, f36 > 0 else { return nil }
        let tex = GPU.shared.texture(pic.width, pic.height, .rgba8Unorm, usage: .shaderRead)
        pic.rgba.withUnsafeBytes { tex.replace(region: MTLRegionMake2D(0, 0, pic.width, pic.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: pic.width * 4) }
        let found = Flare.find(in: tex, srgb: true)
        let scale = lens.focalMM / f36
        let px = scale * Float(max(w, h)) / Float(max(pic.width, pic.height))      // print px per ultra-wide px
        let ratio: Float = { if let a = (meta["heroExposure"] as? NSNumber)?.floatValue, let b = (meta["exposure"] as? NSNumber)?.floatValue, b > 0 { return a / b }; return 1 }()
        let (hx, hy, hw, hh) = hero
        let extra: [LightSource] = found.compactMap { l in
            let x = (l.x - Float(pic.width) / 2) * px + Float(w) / 2, y = (l.y - Float(pic.height) / 2) * px + Float(h) / 2
            if x >= hx && x <= hx + hw && y >= hy && y <= hy + hh { return nil }               // the hero's own view stands
            if x / Float(w) < -0.6 || x / Float(w) > 1.6 || y / Float(h) < -0.6 || y / Float(h) > 1.6 { return nil }
            return LightSource(x: x, y: y, radius: l.radius * px, energy: l.energy * px * px * ratio * gain, blur: 0, pixels: l.pixels)
        }
        print(String(format: "[develop] ultra-wide map: %d lights, %d beyond the hero frame (scale %.2f, exposure x%.2f)", found.count, extra.count, scale, ratio))
        return extra
    }

    /// Where the last development's distances came from (LiDAR or Metric3D), for the report.
    private(set) var lastDepthSource = ""

    /// A frame's LiDAR depth (`<negative>.lidar.f32` + `.lidar.json`, upright, metres) cropped to the
    /// lens's field (fractions of the whole frame); nil when there is none or it's mostly empty.
    static func lidar(beside raw16: URL, cropX: Float, cropY: Float, cropW: Float, cropH: Float) -> DepthMap? {
        let base = raw16.deletingPathExtension()
        guard let meta = (try? Data(contentsOf: base.appendingPathExtension("lidar.json"))).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
              let w = meta["width"] as? Int, let h = meta["height"] as? Int,
              let data = try? Data(contentsOf: base.appendingPathExtension("lidar.f32")), data.count == w * h * 4 else { return nil }
        let full = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let x0 = Int(cropX * Float(w)), y0 = Int(cropY * Float(h))
        let cw = max(Int(cropW * Float(w)), 1), ch = max(Int(cropH * Float(h)), 1)
        var out = [Float](repeating: 0, count: cw * ch), valid = 0
        for y in 0..<ch { for x in 0..<cw {
            let v = full[min(y0 + y, h - 1) * w + min(x0 + x, w - 1)]
            let ok = v.isFinite && v > 0.05 && v < 80
            out[y * cw + x] = ok ? v : 0
            if ok { valid += 1 }
        } }
        // too little measured (out of range, a window, the sky): Metric3D instead
        guard valid > cw * ch / 5 else { print("[develop] LiDAR depth mostly empty (\(valid) of \(cw * ch)): Metric3D instead"); return nil }
        print("[develop] LiDAR depth \(cw)x\(ch) of \(w)x\(h) (\(meta["accuracy"] ?? "?"), \(meta["how"] ?? "?")): \(valid) points measured")
        return DepthMap(width: cw, height: ch, data: out)
    }

    /// What Metric3D says of the scene's far and near ends (by Depth Anything's ordering): a check line.
    static func metricReport(rel: DepthMap, metric: DepthMap) -> String {
        var far: [Float] = [], near: [Float] = [], all: [Float] = []   // (zeros: not measured, skipped)
        let sorted = rel.data.sorted(), lo = sorted[sorted.count / 10], hi = sorted[sorted.count * 9 / 10]
        for y in 0..<metric.height { for x in 0..<metric.width {
            let z = metric.data[y * metric.width + x]
            let r = rel.data[min(y * rel.height / metric.height, rel.height - 1) * rel.width + min(x * rel.width / metric.width, rel.width - 1)]
            if z <= 0.05 { continue }
            all.append(z); if r <= lo { far.append(z) }; if r >= hi { near.append(z) }
        } }
        func med(_ v: [Float]) -> Float { v.isEmpty ? 0 : v.sorted()[v.count / 2] }
        return String(format: "[distances] %dx%d: far tenth %.2f m, near tenth %.2f m, overall %.2f m (min %.2f, max %.2f)",
                      metric.width, metric.height, med(far), med(near), med(all), all.min() ?? 0, all.max() ?? 0)
    }

    /// The lens's 3:2 field, centred (Android cropRect): the 36 mm side spans long / crop.
    static func cropRect(_ w: Int, _ h: Int, _ crop: Float) -> (x: Int, y: Int, w: Int, h: Int) {
        if crop <= 0 { return (0, 0, w, h) }
        let long = Int(Float(max(w, h)) / crop), short = long * 2 / 3
        let cw = w >= h ? long : short, ch = w >= h ? short : long
        return ((w - cw) / 2, (h - ch) / 2, cw, ch)
    }

    /// Exposure: the RAW's mean brightness over the crop matched to the JPEG's (linearised):
    /// what the photographer saw, with the highlights the JPEG clipped still there.
    /// Android reads the RAW at its last mip (it keeps 6 levels: level 5).
    static func matchExposure(_ raw: MTLTexture, jpegCrop: Picture8, rect: SIMD4<Float>) -> Float {
        let lvl = min(5, raw.mipmapLevelCount - 1)
        let lw = max(1, raw.width >> lvl), lh = max(1, raw.height >> lvl)
        var f = [Float16](repeating: 0, count: lw * lh * 4)
        f.withUnsafeMutableBytes { p in raw.getBytes(p.baseAddress!, bytesPerRow: lw * 8, from: MTLRegionMake2D(0, 0, lw, lh), mipmapLevel: lvl) }
        var rawSum = 0.0, n = 0
        let x0 = Int(rect.x * Float(lw)), y0 = Int(rect.y * Float(lh))
        let x1 = min(Int((rect.x + rect.z) * Float(lw)), lw), y1 = min(Int((rect.y + rect.w) * Float(lh)), lh)
        for y in y0..<y1 { for x in x0..<x1 {
            let i = 4 * (y * lw + x)
            rawSum += 0.2126 * Double(f[i]) + 0.7152 * Double(f[i + 1]) + 0.0722 * Double(f[i + 2]); n += 1
        } }
        let small = jpegCrop.scaled(64, max(1, 64 * jpegCrop.height / jpegCrop.width))
        func lin(_ c: UInt8) -> Double { let v = Double(c) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        var jSum = 0.0
        for i in stride(from: 0, to: small.rgba.count, by: 4) {
            jSum += 0.2126 * lin(small.rgba[i]) + 0.7152 * lin(small.rgba[i + 1]) + 0.0722 * lin(small.rgba[i + 2])
        }
        let rawMean = rawSum / Double(max(n, 1)), jpg = jSum / Double(small.width * small.height)
        return Float(min(max(jpg / max(rawMean, 1e-5), 0.05), 50))
    }
}
