import CoreImage
import CoreML
import CoreVideo
import Foundation

/// Metric3D v2 ViT-Small (BSD-2) on Core ML (scripts/convert_metric3d.py, from the Android
/// app's ONNX): depth in metres for a 1000 px focal length; real metres = output x
/// (focal px / 1000). Used only to calibrate Depth Anything's relative depth (Android
/// engine/MetricDepth.kt): disparity_metric ~ a * disparity_relative + b, fitted robustly.
final class MetricDepthModel {
    private let portrait: MLModel, landscape: MLModel

    /// On the Mac, Metric3D runs on the CPU: on the GPU, MPSGraph now and then fails an internal
    /// assertion during its prediction ("shape.count = 0 != strides.count = 3"), killing the app.
    static var defaultUnits: MLComputeUnits {
        switch ProcessInfo.processInfo.environment["VS_UNITS_METRIC"] ?? ProcessInfo.processInfo.environment["VS_UNITS"] {
        case "gpu": return .cpuAndGPU
        case "cpu": return .cpuOnly
        case "ane": return .cpuAndNeuralEngine
        case "all": return .all
        default: break
        }
        return .cpuOnly
    }

    init(units: MLComputeUnits = MetricDepthModel.defaultUnits) throws {
        portrait = try Self.load("Metric3Dv2Small_portrait", units)
        landscape = try Self.load("Metric3Dv2Small_landscape", units)
    }

    private static func load(_ name: String, _ units: MLComputeUnits) throws -> MLModel {
        var compiled = DepthModel.modelsDir.appendingPathComponent("\(name).mlmodelc")
        if let bundled = DepthModel.bundled(name) { compiled = bundled }
        else if !FileManager.default.fileExists(atPath: compiled.path) {
            let pkg = DepthModel.packageURL("x").deletingLastPathComponent().appendingPathComponent("\(name).mlpackage")
            let tmp = try MLModel.compileModel(at: pkg)
            try? FileManager.default.removeItem(at: compiled)
            try FileManager.default.moveItem(at: tmp, to: compiled)
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = units
        return try MLModel(contentsOf: compiled, configuration: cfg)
    }

    /// Metric depth (metres) for an upright picture, at 518 px on the long side, not turned
    /// (as on Android). `focalOverLong`: the camera's focal length over its sensor's long side.
    func estimate(_ upright: Picture8, focalOverLong: Float) throws -> DepthMap {
        let isPortrait = upright.height > upright.width
        let w = isPortrait ? 392 : 518, h = isPortrait ? 518 : 392
        guard let buffer = upright.scaled(w, h).pixelBuffer() else { throw NSError(domain: "MetricDepth", code: 1) }
        let input = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: buffer)])
        let out = try (isPortrait ? portrait : landscape).prediction(from: input)
        guard let arr = out.featureValue(for: "depth")?.multiArrayValue else { throw NSError(domain: "MetricDepth", code: 2) }
        let shape = arr.shape.map(\.intValue)
        let oh = shape[shape.count - 2], ow = shape[shape.count - 1]
        var d: [Float] = arr.dataType == .float16 ? MLShapedArray<Float16>(arr).scalars.map(Float.init) : MLShapedArray<Float>(arr).scalars
        let k = focalOverLong * Float(max(w, h)) / 1000
        for i in d.indices { d[i] *= k }
        return DepthMap(width: ow, height: oh, data: d)
    }

    /// Fits disparity_metric = a * rel + b over the frame (both maps sampled on a 48 x 48
    /// grid), weighted by 1 / disparity^2 (about log depth, so a far wall counts as much as
    /// a near table), with two rounds of outlier rejection. Returns (a, b). Android: MetricDepth.fit.
    static func fit(rel: DepthMap, metric: DepthMap) -> (a: Float, b: Float) {
        var xs: [Float] = [], ys: [Float] = []
        let n = 48
        for j in 0..<n {
            for i in 0..<n {
                let fx = (Float(i) + 0.5) / Float(n), fy = (Float(j) + 0.5) / Float(n)
                let r = rel.data[min(Int(fy * Float(rel.height)), rel.height - 1) * rel.width + min(Int(fx * Float(rel.width)), rel.width - 1)]
                let z = metric.data[min(Int(fy * Float(metric.height)), metric.height - 1) * metric.width + min(Int(fx * Float(metric.width)), metric.width - 1)]
                if z > 0.05 && z < 80 { xs.append(r); ys.append(1 / z) }
            }
        }
        var keep = [Bool](repeating: true, count: xs.count)
        var a: Float = 1, b: Float = 0
        for _ in 0..<3 {
            var sw = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0
            for i in xs.indices where keep[i] {
                let w = 1.0 / Double(max(ys[i] * ys[i], 0.0025))
                let x = Double(xs[i]), y = Double(ys[i])
                sw += w; sx += w * x; sy += w * y; sxx += w * x * x; sxy += w * x * y
            }
            let den = sw * sxx - sx * sx
            if abs(den) < 1e-12 { return (a, b) }
            a = Float((sw * sxy - sx * sy) / den); b = Float((sy - Double(a) * sx) / sw)
            let res = xs.indices.map { abs(ys[$0] - (a * xs[$0] + b)) / ys[$0] }
            let med = res.sorted()[res.count / 2]
            keep = res.map { $0 <= 3 * max(med, 0.02) }
        }
        return (a, b)
    }
}
