import MetalKit
import SwiftUI

/// What the finder shows: a developed frame and the part of it the lens frames.
struct FinderImage {
    let texture: MTLTexture
    /// The lens's field in the frame's uv (origin, size).
    let crop: CGRect
    let gain: Float
    /// The depth map (upright, the whole frame), drawn in place of the picture when `showDepth`.
    var depth: MTLTexture? = nil
    var showDepth = false
    /// The texture is a print (display-referred): shown as it is, not exposed and encoded.
    var printed = false
}

/// Mirrors `FinderParams` in Finder.metal.
private struct FinderParams {
    var cropOrigin: SIMD2<Float>
    var cropSize: SIMD2<Float>
    var gain: Float
    var showDepth: Int32
    var printed: Int32
}

/// An MTKView that draws a FinderImage (redrawn when it changes).
struct FinderMetalView: UIViewRepresentable {
    let image: FinderImage?

    func makeCoordinator() -> Renderer { Renderer() }

    func makeUIView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: GPU.shared.device)
        v.colorPixelFormat = .bgra8Unorm
        v.clearColor = MTLClearColor(red: 0.06, green: 0.06, blue: 0.06, alpha: 1)
        v.enableSetNeedsDisplay = true
        v.isPaused = true
        v.delegate = context.coordinator
        return v
    }

    func updateUIView(_ v: MTKView, context: Context) {
        context.coordinator.image = image
        v.setNeedsDisplay()
    }

    final class Renderer: NSObject, MTKViewDelegate {
        var image: FinderImage?
        private lazy var pipeline: MTLRenderPipelineState = {
            let gpu = GPU.shared
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = gpu.library.makeFunction(name: "finder_vertex")
            d.fragmentFunction = gpu.library.makeFunction(name: "finder_fragment")
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            return try! gpu.device.makeRenderPipelineState(descriptor: d)
        }()

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { view.setNeedsDisplay() }

        func draw(in view: MTKView) {
            guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let cb = GPU.shared.queue.makeCommandBuffer(),
                  let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
            if let img = image {
                var p = FinderParams(cropOrigin: SIMD2(Float(img.crop.minX), Float(img.crop.minY)),
                                     cropSize: SIMD2(Float(img.crop.width), Float(img.crop.height)), gain: img.gain,
                                     showDepth: img.showDepth && img.depth != nil ? 1 : 0, printed: img.printed ? 1 : 0)
                enc.setRenderPipelineState(pipeline)
                enc.setFragmentTexture(img.texture, index: 0)
                enc.setFragmentTexture(img.depth ?? img.texture, index: 1)
                enc.setFragmentBytes(&p, length: MemoryLayout<FinderParams>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            enc.endEncoding()
            cb.present(drawable)
            cb.commit()
        }
    }
}
