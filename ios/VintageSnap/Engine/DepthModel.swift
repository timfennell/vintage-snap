import CoreImage
import CoreML
import CoreVideo
import Foundation

/// A depth map from the network: relative disparity (near = large), normalised 0...1,
/// upright, row 0 at the top (Android engine/Depth.kt DepthMap).
struct DepthMap {
    let width: Int, height: Int
    let data: [Float]
}

/// Depth Anything V2 Small (Apache-2.0) on Core ML, converted at the Android app's
/// input size (scripts/convert_depth.py): the same pre- and post-processing as
/// Android's DepthEstimator, so the two give the same map.
final class DepthModel {
    static let inH = 770, inW = 1036            // the prints' landscape input
    /// This model's landscape input (the live finder's is 168 x 224).
    let inH: Int, inW: Int

    /// The Mac's Neural Engine compiler refuses these models at this size, and retrying it
    /// costs a minute per launch: the Mac uses the GPU. The iPhone tries the Neural Engine.
    static var defaultUnits: MLComputeUnits {
        // `VS_UNITS`: all / gpu / cpu / ane, for timing on a device
        switch ProcessInfo.processInfo.environment["VS_UNITS"] {
        case "gpu": return .cpuAndGPU
        case "cpu": return .cpuOnly
        case "ane": return .cpuAndNeuralEngine
        case "all": return .all
        default: break
        }
        // The CPU everywhere (iPhone 13, 2026-11-21: Depth Anything 2.0 s and Metric3D 1.3 s with the
        // load; the Neural Engine took 100 s and 63 s, retrying a compile it refuses, the GPU 4 s and 10.5 s)
        return .cpuOnly
    }
    let model: MLModel
    let loadSeconds: Double

    /// The .mlpackage: `VS_MODELS/<name>`, else Mike 1 on the Mac, else Application Support/models.
    static func packageURL(_ base: String) -> URL {
        let name = base + ".mlpackage"
        if let p = ProcessInfo.processInfo.environment["VS_MODELS"] { return URL(fileURLWithPath: p).appendingPathComponent(name) }
        #if targetEnvironment(macCatalyst)
        return URL(fileURLWithPath: "/Volumes/Mike 1/relens_models/coreml").appendingPathComponent(name)
        #else
        return modelsDir.appendingPathComponent(name)
        #endif
    }

    /// A model compiled into the app (scripts/bundle_models.sh: phone builds).
    static func bundled(_ name: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: "mlmodelc", subdirectory: "Models")
    }

    static var modelsDir: URL {
        // Under the app's own folder: on the Mac (not sandboxed) Application Support is shared.
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "app.vintagesnap").appendingPathComponent("models")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Compiles the package once (kept in Application Support), then loads it on all compute units.
    init(units: MLComputeUnits = DepthModel.defaultUnits, inH: Int = DepthModel.inH, inW: Int = DepthModel.inW) throws {
        let t0 = Date()
        self.inH = inH; self.inW = inW
        let base = "DepthAnythingV2Small_\(inH)x\(inW)"
        var compiled = Self.modelsDir.appendingPathComponent(base + ".mlmodelc")
        if let bundled = Self.bundled(base) { compiled = bundled }
        else if !FileManager.default.fileExists(atPath: compiled.path) {
            let tmp = try MLModel.compileModel(at: Self.packageURL(base))
            try? FileManager.default.removeItem(at: compiled)
            try FileManager.default.moveItem(at: tmp, to: compiled)
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = units
        model = try MLModel(contentsOf: compiled, configuration: cfg)
        loadSeconds = Date().timeIntervalSince(t0)
    }

    /// Depth for an upright picture, and the small upright picture the network saw (the
    /// edges' guide). As on Android: scaled (bilinear, Picture8.scaled) to 770 x 1036 in
    /// its own orientation, a portrait one turned a quarter turn anticlockwise for the
    /// landscape network, the 1st-99th percentile normalised to 0...1, turned back.
    func estimate(_ upright: Picture8) throws -> (map: DepthMap, seen: Picture8) {
        let portrait = upright.height > upright.width
        let seen = upright.scaled(portrait ? inH : inW, portrait ? inW : inH)
        let input8 = portrait ? seen.turnedAnticlockwise() : seen
        guard let buffer = input8.pixelBuffer() else { throw NSError(domain: "DepthModel", code: 1) }
        let input = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: buffer)])
        let out = try model.prediction(from: input)
        guard let arr = out.featureValue(for: "disparity")?.multiArrayValue else { throw NSError(domain: "DepthModel", code: 2) }
        // 1 x 770 x 1036, row-major (half floats from the Float16 model)
        let raw: [Float] = arr.dataType == .float16 ? MLShapedArray<Float16>(arr).scalars.map(Float.init) : MLShapedArray<Float>(arr).scalars
        var map = Self.normalise(raw)
        var w = inW, h = inH
        if portrait {                                          // a quarter turn clockwise, back upright
            var rot = [Float](repeating: 0, count: map.count)
            for y in 0..<h { for x in 0..<w { rot[x * h + (h - 1 - y)] = map[y * w + x] } }
            map = rot; swap(&w, &h)
        }
        return (DepthMap(width: w, height: h, data: map), seen)
    }

    /// Robust 0...1 range (1st to 99th percentile) so a stray pixel doesn't squash the rest.
    static func normalise(_ raw: [Float]) -> [Float] {
        let s = raw.sorted()
        let lo = s[Int(Double(s.count) * 0.01)], hi = s[Int(Double(s.count) * 0.99)]
        let k = 1 / max(hi - lo, 1e-6)
        return raw.map { min(max(($0 - lo) * k, 0), 1) }
    }
}
