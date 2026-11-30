import CoreML
import Foundation
import Metal

/// ML upres after stacking (Android 0.1.26 UpresML): the print's source (the stacked or
/// super-resolved RAW, or the JPEG) at the camera's own detail, enlarged 4x by Real-ESRGAN's
/// compact general model (realesr-general-x4v3, BSD-3-Clause; scripts/convert_upres.py) in tiles
/// through Core ML, then fitted to the print's size on the GPU. The model sees an 8-bit picture:
/// for a RAW source, what it clipped (the highlights over white) is taken back from the RAW itself,
/// so the print keeps its range. Grain, halation and the lens come after, as ever.
enum UpresML {
    static let tile = 192, pad = 12
    static let inMax = 2304                  // the model's input long side at most (its output is 4x)
    static let modelName = "RealESRGANGeneralX4v3_216"

    private struct Params { var srcRect: SIMD4<Float>; var linear: Int32; var exposure: Float; var lod: Float }

    /// The model is in the app (phone builds) or on Mike 1 (the Mac).
    static var available: Bool {
        DepthModel.bundled(modelName) != nil || FileManager.default.fileExists(atPath: DepthModel.modelsDir.appendingPathComponent(modelName + ".mlmodelc").path)
            || FileManager.default.fileExists(atPath: DepthModel.packageURL(modelName).path)
    }

    nonisolated(unsafe) private static var loaded: MLModel?
    private static func model() throws -> MLModel {
        if let m = loaded { return m }
        var compiled = DepthModel.modelsDir.appendingPathComponent(modelName + ".mlmodelc")
        if let b = DepthModel.bundled(modelName) { compiled = b }
        else if !FileManager.default.fileExists(atPath: compiled.path) {
            let tmp = try MLModel.compileModel(at: DepthModel.packageURL(modelName))
            try? FileManager.default.removeItem(at: compiled)
            try FileManager.default.moveItem(at: tmp, to: compiled)
        }
        let cfg = MLModelConfiguration()
        // a small convolutional net: the Neural Engine's kind of work (VS_UPRES_UNITS=cpu|gpu to compare)
        switch ProcessInfo.processInfo.environment["VS_UPRES_UNITS"] {
        case "cpu": cfg.computeUnits = .cpuOnly
        case "gpu": cfg.computeUnits = .cpuAndGPU
        default: cfg.computeUnits = .all
        }
        let m = try MLModel(contentsOf: compiled, configuration: cfg)
        loaded = m
        return m
    }

    /// An RGBA16F texture (with mips) of `outW` x `outH` in the source's own encoding, or nil.
    static func run(src: MTLTexture, srcRect: SIMD4<Float>, linear: Bool, exposure: Float,
                    nativeW: Int, nativeH: Int, outW: Int, outH: Int) throws -> MTLTexture {
        let t0 = Date()
        let gpu = GPU.shared
        let net = try model()
        // the model's input: the crop at the camera's own resolution (no larger than inMax)
        let k = min(1, Float(inMax) / Float(max(nativeW, nativeH)))
        let iw = Int(Float(nativeW) * k), ih = Int(Float(nativeH) * k)
        let inTex = gpu.texture(iw, ih, .rgba8Unorm)
        var P = Params(srcRect: srcRect, linear: linear ? 1 : 0, exposure: exposure, lod: 0)
        do {
            let cb = gpu.queue.makeCommandBuffer()!, enc = cb.makeComputeCommandEncoder()!
            enc.setTexture(src, index: 0); enc.setTexture(inTex, index: 1)
            enc.setBytes(&P, length: MemoryLayout<Params>.stride, index: 0)
            gpu.dispatch(enc, gpu.kernel("upres_in"), iw, ih)
            enc.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        }
        var inBuf = [UInt8](repeating: 0, count: iw * ih * 4)
        inBuf.withUnsafeMutableBytes { inTex.getBytes($0.baseAddress!, bytesPerRow: iw * 4, from: MTLRegionMake2D(0, 0, iw, ih), mipmapLevel: 0) }

        // the model, tile by tile (each with a margin it sees but doesn't keep; at the picture's
        // edges the edge pixels repeated, so every tile is the model's one size), straight into
        // the 4x texture
        let T = tile + 2 * pad, OT = 4 * T
        let ow = iw * 4, oh = ih * 4
        let levels = 1 + min(6, Int(log2(Float(max(ow, oh)))))
        let mlTex = gpu.texture(ow, oh, .rgba8Unorm, levels: levels)
        let input = try MLMultiArray(shape: [1, 3, NSNumber(value: T), NSNumber(value: T)], dataType: .float32)
        let ip = input.dataPointer.bindMemory(to: Float.self, capacity: 3 * T * T)
        var tileOut = [UInt8](repeating: 255, count: tile * 4 * tile * 4 * 4)
        var ty = 0
        while ty < ih {
            var tx = 0
            while tx < iw {
                let x0 = tx - pad, y0 = ty - pad
                for y in 0..<T {
                    let sy = min(max(y0 + y, 0), ih - 1)
                    for x in 0..<T {
                        let sx = min(max(x0 + x, 0), iw - 1)
                        let i = (sy * iw + sx) * 4, o = y * T + x
                        ip[o] = Float(inBuf[i]) / 255; ip[T * T + o] = Float(inBuf[i + 1]) / 255; ip[2 * T * T + o] = Float(inBuf[i + 2]) / 255
                    }
                }
                let r = try net.prediction(from: MLDictionaryFeatureProvider(dictionary: ["input": MLFeatureValue(multiArray: input)]))
                guard let out = r.featureValue(for: "output")?.multiArrayValue else { throw NSError(domain: "UpresML", code: 1) }
                // keep only the tile's own part (not its margin)
                let kw = min(tile, iw - tx) * 4, kh = min(tile, ih - ty) * 4
                let plane = OT * OT
                func put(_ get: (Int) -> Float) {
                    for y in 0..<kh {
                        let row = (y + 4 * pad) * OT + 4 * pad
                        for x in 0..<kw {
                            let o = row + x, d = (y * kw + x) * 4
                            tileOut[d] = UInt8(min(max(get(o), 0), 1) * 255 + 0.5)
                            tileOut[d + 1] = UInt8(min(max(get(plane + o), 0), 1) * 255 + 0.5)
                            tileOut[d + 2] = UInt8(min(max(get(2 * plane + o), 0), 1) * 255 + 0.5)
                            tileOut[d + 3] = 255
                        }
                    }
                }
                if out.dataType == .float16 {
                    let p = out.dataPointer.bindMemory(to: Float16.self, capacity: 3 * plane)
                    put { Float(p[$0]) }
                } else {
                    let p = out.dataPointer.bindMemory(to: Float.self, capacity: 3 * plane)
                    put { p[$0] }
                }
                tileOut.withUnsafeBytes {
                    mlTex.replace(region: MTLRegionMake2D(tx * 4, ty * 4, kw, kh), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: kw * 4)
                }
                tx += tile
            }
            ty += tile
        }
        let tModel = Date().timeIntervalSince(t0)
        // to the print's size, and back to the source's encoding
        let out = gpu.texture(outW, outH, .rgba16Float, mips: true)
        P.lod = max(0, log2(Float(ow) / Float(outW)))
        let cb = gpu.queue.makeCommandBuffer()!
        let blit = cb.makeBlitCommandEncoder()!
        blit.generateMipmaps(for: mlTex)
        blit.endEncoding()
        let enc = cb.makeComputeCommandEncoder()!
        enc.setTexture(mlTex, index: 0); enc.setTexture(src, index: 1); enc.setTexture(out, index: 2)
        enc.setBytes(&P, length: MemoryLayout<Params>.stride, index: 0)
        gpu.dispatch(enc, gpu.kernel("upres_out"), outW, outH)
        enc.endEncoding()
        let b2 = cb.makeBlitCommandEncoder()!
        b2.generateMipmaps(for: out)
        b2.endEncoding()
        cb.commit(); cb.waitUntilCompleted()
        print(String(format: "[upres] %dx%d -> %dx%d (model %.1f s) -> %dx%d, %.1f s", iw, ih, ow, oh, tModel, outW, outH, Date().timeIntervalSince(t0)))
        return out
    }
}
