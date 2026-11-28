import Foundation
import Metal
import simd

/// Frames shot by the Android app (RAW negatives), standing in for the live camera
/// on the Mac and the simulator. Private photos: they stay on Mike 1, never in the repo.
/// `VS_TEST_ROLL` overrides the folder; on a phone it would be Documents/TestRoll.
struct TestRoll {
    struct Frame: Identifiable {
        let raw16: URL
        var id: String { raw16.path }
        var name: String { raw16.deletingPathExtension().lastPathComponent }
    }

    /// The Nothing Phone (3a) Pro's main camera, which took them: ~24 mm on the 36 mm side.
    /// Its focal length over the sensor's long side (5.56 / 8.19 mm).
    static let focalOverLong: Float = 5.56 / 8.19
    static let camera = PhoneCamera(id: "testroll-main", name: "test roll", f36: 24, longPx: 4096, shortPx: 3072)

    static var folder: URL {
        if let p = ProcessInfo.processInfo.environment["VS_TEST_ROLL"] { return URL(fileURLWithPath: p) }
        #if targetEnvironment(macCatalyst)
        return URL(fileURLWithPath: "/Volumes/Mike 1/vintage_snap_ios/test_roll/android")
        #else
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("TestRoll")
        #endif
    }

    /// Every RAW negative under the folder, newest app first, in shooting order.
    static func frames() -> [Frame] {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return [] }
        var out: [Frame] = []
        for case let u as URL in e where u.pathExtension == "raw16" {
            if FileManager.default.fileExists(atPath: u.deletingPathExtension().appendingPathExtension("rawmeta.json").path) {
                out.append(Frame(raw16: u))
            }
        }
        return out.sorted { a, b in
            let av = a.raw16.path.contains("app.vintagesnap"), bv = b.raw16.path.contains("app.vintagesnap")
            return av != bv ? av : a.raw16.path < b.raw16.path
        }
    }
}

/// The finder's exposure: middle grey (0.18) at the frame's log-average luminance,
/// metered from a small mip level (a centre-weighted average, as a camera's meter).
enum Meter {
    static func gain(for tex: MTLTexture) -> Float {
        var level = 0
        while level < tex.mipmapLevelCount - 1 && (tex.width >> level) > 64 { level += 1 }
        let w = max(1, tex.width >> level), h = max(1, tex.height >> level)
        var px = [Float16](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { p in
            tex.getBytes(p.baseAddress!, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: level)
        }
        var sum: Float = 0, wsum: Float = 0
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let lum = 0.2126 * Float(px[i]) + 0.7152 * Float(px[i + 1]) + 0.0722 * Float(px[i + 2])
                let dx = (Float(x) + 0.5) / Float(w) - 0.5, dy = (Float(y) + 0.5) / Float(h) - 0.5
                let wt = 1 / (1 + 4 * (dx * dx + dy * dy))
                sum += wt * log(max(lum, 1e-5)); wsum += wt
            }
        }
        return 0.18 / exp(sum / max(wsum, 1e-6))
    }
}

/// The lens's 3:2 field in an upright frame: the 36 mm side spans the frame's long
/// side / crop, centred; portrait frames give a portrait field.
func lensCrop(frameW: Int, frameH: Int, crop: Float) -> CGRect {
    let long = Float(max(frameW, frameH)), short = Float(min(frameW, frameH))
    let fl = long / crop
    let fs = min(fl * 2 / 3, short / crop)
    let (cw, ch) = frameW >= frameH ? (fl, fs) : (fs, fl)
    let u = CGFloat(cw / Float(frameW)), v = CGFloat(ch / Float(frameH))
    return CGRect(x: (1 - u) / 2, y: (1 - v) / 2, width: u, height: v)
}
