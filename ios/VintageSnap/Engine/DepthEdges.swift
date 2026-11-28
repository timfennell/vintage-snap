import Metal
import simd

private struct JbuParams { var warp: SIMD4<Float>; var warpFZ: SIMD2<Float>; var sigmaRange: Float }
private struct RefineParams { var step: Int32; var sigmaRange: Float }

/// The network's disparity to the full-resolution picture's size along its edges
/// (Android LensEngine: "depth upsample (JBU)" then "depth edge snap", the same sigmas).
enum DepthEdges {
    /// `dispLo`: the network's map; `guide`: the picture the network saw, at the map's size
    /// (sRGB); `src`: the full-resolution linear picture. Out: an R32F texture of src's size.
    /// `warp` / `warpFZ`: a shift lens's keystone (none: (0, 1, 0, 1), (1, 1)).
    static func upsample(_ dispLo: DepthMap, guide: Picture8, src: MTLTexture,
                         warp: SIMD4<Float> = SIMD4(0, 1, 0, 1), warpFZ: SIMD2<Float> = SIMD2(1, 1)) -> MTLTexture {
        let gpu = GPU.shared
        let lo = gpu.texture(dispLo.width, dispLo.height, .r32Float, usage: .shaderRead)
        dispLo.data.withUnsafeBytes { p in
            lo.replace(region: MTLRegionMake2D(0, 0, dispLo.width, dispLo.height), mipmapLevel: 0,
                       withBytes: p.baseAddress!, bytesPerRow: dispLo.width * 4)
        }
        // The picture the network saw, at the map's size (Android: createScaledBitmap(seen, w, h)).
        let gp = (guide.width == dispLo.width && guide.height == dispLo.height) ? guide : guide.scaled(dispLo.width, dispLo.height)
        let g = gpu.texture(dispLo.width, dispLo.height, .rgba8Unorm, usage: .shaderRead)
        gp.rgba.withUnsafeBytes { p in
            g.replace(region: MTLRegionMake2D(0, 0, gp.width, gp.height), mipmapLevel: 0, withBytes: p.baseAddress!, bytesPerRow: gp.width * 4)
        }

        let w = src.width, h = src.height
        var disp = gpu.texture(w, h, .r32Float)
        var tmp = gpu.texture(w, h, .r32Float)
        let cb = gpu.queue.makeCommandBuffer()!
        let enc = cb.makeComputeCommandEncoder()!
        var jp = JbuParams(warp: warp, warpFZ: warpFZ, sigmaRange: 0.08)
        enc.setTexture(lo, index: 0); enc.setTexture(g, index: 1); enc.setTexture(src, index: 2); enc.setTexture(disp, index: 3)
        enc.setBytes(&jp, length: MemoryLayout<JbuParams>.stride, index: 0)
        gpu.dispatch(enc, gpu.kernel("jbu"), w, h)
        // a-trous cross-bilateral at full resolution, steps 1, 2, 4
        for step in [1, 2, 4] {
            var rp = RefineParams(step: Int32(step), sigmaRange: 0.05)
            enc.setTexture(disp, index: 0); enc.setTexture(src, index: 1); enc.setTexture(tmp, index: 2)
            enc.setBytes(&rp, length: MemoryLayout<RefineParams>.stride, index: 0)
            gpu.dispatch(enc, gpu.kernel("refine"), w, h)
            swap(&disp, &tmp)
        }
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return disp
    }
}
