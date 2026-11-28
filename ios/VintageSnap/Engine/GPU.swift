import Metal

/// The Metal device, queue and compiled shader library, shared by every pass.
final class GPU {
    static let shared = GPU()

    let device: MTLDevice
    let queue: MTLCommandQueue
    let library: MTLLibrary
    private var pipelines: [String: MTLComputePipelineState] = [:]

    private init() {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue(),
              let lib = d.makeDefaultLibrary() else { fatalError("no Metal device or shader library") }
        device = d; queue = q; library = lib
    }

    /// A compute pipeline for a kernel in the app's .metal files, built once.
    func kernel(_ name: String) -> MTLComputePipelineState {
        if let p = pipelines[name] { return p }
        guard let f = library.makeFunction(name: name),
              let p = try? device.makeComputePipelineState(function: f) else { fatalError("no kernel \(name)") }
        pipelines[name] = p
        return p
    }

    /// Run a kernel over a width x height grid (one thread per pixel).
    func dispatch(_ enc: MTLComputeCommandEncoder, _ p: MTLComputePipelineState, _ w: Int, _ h: Int) {
        enc.setComputePipelineState(p)
        let tw = p.threadExecutionWidth, th = max(1, p.maxTotalThreadsPerThreadgroup / tw)
        enc.dispatchThreads(MTLSize(width: w, height: h, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
    }

    /// A texture; `mips`: the full chain, or `levels` to stop sooner (Android's work texture: 7).
    func texture(_ w: Int, _ h: Int, _ format: MTLPixelFormat, mips: Bool = false, levels: Int = 0,
                 usage: MTLTextureUsage = [.shaderRead, .shaderWrite]) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: mips || levels > 1)
        if levels > 0 { d.mipmapLevelCount = levels }
        d.usage = usage
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { fatalError("texture \(w)x\(h)") }
        return t
    }
}
