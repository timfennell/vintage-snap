import Metal
import simd

/// Mirrors `RawParams` in RawDevelop.metal.
private struct HotParams { var black: Float; var white: Float }

private struct RawParams {
    var camToXyz: simd_float3x3
    var black: SIMD4<Float>
    var neutral: SIMD4<Float>
    var white: Float
    var cfa: Int32
    var rotate: Int32
    var hasShading: Int32
}

/// Develops a RAW negative on the GPU (Android RawDeveloper + rawdev.comp): levels,
/// lens shading, demosaic, white balance with clipped highlights going white,
/// camera -> XYZ -> linear sRGB. Out: an upright, scene-linear RGBA16F texture with mips.
enum RawDeveloper {
    /// The lens shading gains as a texture (a 1 x 1 of ones when the negative has none).
    static func shadingTexture(_ neg: RawNegative) -> (MTLTexture, Bool) {
        let hasShading = neg.shadingW > 0 && neg.shadingH > 0 && neg.shading.count >= neg.shadingW * neg.shadingH * 4
        let sw = hasShading ? neg.shadingW : 1, sh = hasShading ? neg.shadingH : 1
        let shading = GPU.shared.texture(sw, sh, .rgba16Float, usage: .shaderRead)
        let gains: [Float16] = hasShading ? neg.shading.prefix(sw * sh * 4).map { Float16($0) } : [1, 1, 1, 1]
        gains.withUnsafeBytes { p in
            shading.replace(region: MTLRegionMake2D(0, 0, sw, sh), mipmapLevel: 0,
                            withBytes: p.baseAddress!, bytesPerRow: sw * 8)
        }
        return (shading, hasShading)
    }

    static func develop(_ neg: RawNegative) -> MTLTexture {
        let gpu = GPU.shared
        let raw = gpu.texture(neg.width, neg.height, .r16Uint, usage: .shaderRead)
        neg.values.withUnsafeBytes { p in
            raw.replace(region: MTLRegionMake2D(0, 0, neg.width, neg.height), mipmapLevel: 0,
                        withBytes: p.baseAddress!, bytesPerRow: neg.width * 2)
        }
        let (shading, hasShading) = shadingTexture(neg)
        let (uw, uh) = neg.uprightSize
        let out = gpu.texture(uw, uh, .rgba16Float, mips: true)
        var params = RawParams(camToXyz: neg.forward, black: neg.black,
                               neutral: SIMD4(neg.neutral, 0), white: neg.white,
                               cfa: Int32(neg.cfa), rotate: Int32(neg.orientation), hasShading: hasShading ? 1 : 0)
        let cb = gpu.queue.makeCommandBuffer()!
        let enc = cb.makeComputeCommandEncoder()!
        // hot and stuck photosites out first, into a clean copy the demosaic reads
        let clean = gpu.texture(neg.width, neg.height, .r16Uint, usage: [.shaderRead, .shaderWrite])
        var hp = HotParams(black: (neg.black.x + neg.black.y + neg.black.z + neg.black.w) / 4, white: neg.white)
        enc.setTexture(raw, index: 0); enc.setTexture(clean, index: 1)
        enc.setBytes(&hp, length: MemoryLayout<HotParams>.stride, index: 0)
        gpu.dispatch(enc, gpu.kernel("hotpix"), neg.width, neg.height)
        enc.setTexture(clean, index: 0)
        enc.setTexture(shading, index: 1)
        enc.setTexture(out, index: 2)
        enc.setBytes(&params, length: MemoryLayout<RawParams>.stride, index: 0)
        gpu.dispatch(enc, gpu.kernel("rawdev"), neg.width, neg.height)
        enc.endEncoding()
        let blit = cb.makeBlitCommandEncoder()!
        blit.generateMipmaps(for: out)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return out
    }
}
