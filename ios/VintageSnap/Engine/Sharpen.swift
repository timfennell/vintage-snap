import Metal

enum Sharpen {
    /// Capture sharpening (Sharpen.metal): an unsharp mask on brightness, held to the neighbours' range.
    static func apply(_ src: MTLTexture, amount: Float, radius: Float = 1) -> MTLTexture {
        let gpu = GPU.shared
        let out = gpu.texture(src.width, src.height, .rgba16Float, mips: true)
        var p = SIMD2<Float>(amount, radius)
        let cb = gpu.queue.makeCommandBuffer()!
        let enc = cb.makeComputeCommandEncoder()!
        enc.setTexture(src, index: 0); enc.setTexture(out, index: 1)
        enc.setBytes(&p, length: 8, index: 0)
        gpu.dispatch(enc, gpu.kernel("sharpen"), src.width, src.height)
        enc.endEncoding()
        let blit = cb.makeBlitCommandEncoder()!
        blit.generateMipmaps(for: out)
        blit.endEncoding()
        cb.commit(); cb.waitUntilCompleted()
        return out
    }
}
