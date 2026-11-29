import MetalKit
import simd
import SwiftUI

private struct EyeParams {
    var inner: SIMD4<Float>
    var size: SIMD2<Float>
    var k: Float
    var ca: Float
    var wall: Float
    var corner: Float
    var warp: SIMD4<Float>
    var warpFZ: SIMD2<Float>
    var focus: SIMD2<Float>
    var dir: SIMD2<Float>
    var dPerPx: Float
    var rPerD: Float
    var maxR: Float
    var halfDof: Float
    var uvRect: SIMD4<Float>
    var hasDepth: Float = 0
    var depthA: Float = 0
    var depthB: Float = 0
    var focusD: Float = 0
    var prismC = SIMD2<Float>(0, 0)
    var prismR: Float = 0
    var prismShift: Float = 0
    var prisms: Float = 0
    var soft: Float = 0
    var fxAxes: Float = 0, fxStar: Float = 0, fxSpectral: Float = 0, fxGlow: Float = 0, fxSoften: Float = 0, fxVeil: Float = 0
}

/// A live picture for the finder: the camera's newest frame as a texture, and the part of it the lens frames.
final class LiveFrames {
    var texture: MTLTexture?
    var uvRect = SIMD4<Float>(0, 0, 1, 1)
}

/// What a tilt or shift lens does to the live picture (all in glass fractions / lens terms).
struct FinderMovement: Equatable {
    var keystone = SIMD2<Float>(0, 0)          // radians (Movements.keystone)
    var tiltD = SIMD2<Float>(0, 0)             // dioptres at the half-diagonal (Movements.tiltDioptres)
    var focus = SIMD2<Float>(0.5, 0.5)         // the focus point, fractions
    var focalMM: Float = 50
    var fNumber: Float = 2
    /// The focus ring's distance (metres; infinity: the scene's far end; nil: autofocus on the
    /// focus point, at the live depth's distance there).
    var focusM: Float? = nil
    /// The DOF preview lever held: the live depth blurs the picture at the set aperture.
    var dofPreview = false
    /// The lens wide open (the split prism sees it so).
    var maxAperture: Float = 2
    /// The lens's breathing at its focus: the field narrows (>1) or widens (Android 0.1.21).
    var breathe: Float = 1
    /// An effect filter's look in the finder: (star lines, strength, spectral, glow, soften, veil).
    var effects = [Float](repeating: 0, count: 6)
}

/// The finder's picture through VC's eyepiece (EyepieceFinder.metal): the glass with its
/// pincushion, and round it, in a `margin` that overflows the glass's frame, its light blooming
/// out over the body. Place it at the glass's size: it draws `margin` points beyond on all sides.
struct EyepieceFinder: UIViewRepresentable {
    let picture: CGImage?
    var margin: CGFloat = 180
    var cornerRadius: CGFloat = 6
    var movement = FinderMovement()
    /// The camera's frames (a phone): drawn continuously instead of `picture`.
    var live: LiveFrames? = nil
    /// The live depth map (the split prism, the DOF preview).
    var depth: LiveDepth? = nil

    func makeCoordinator() -> Renderer { Renderer() }

    func makeUIView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: GPU.shared.device)
        v.colorPixelFormat = .bgra8Unorm
        v.isOpaque = false
        v.backgroundColor = .clear
        v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        (v.layer as? CAMetalLayer)?.isOpaque = false
        v.enableSetNeedsDisplay = true
        v.isPaused = true
        v.isUserInteractionEnabled = false
        v.delegate = context.coordinator
        return v
    }

    func updateUIView(_ v: MTKView, context: Context) {
        let r = context.coordinator
        r.margin = margin; r.corner = cornerRadius; r.movement = movement; r.live = live; r.depth = depth
        v.isPaused = live == nil
        v.enableSetNeedsDisplay = live == nil
        if r.source !== picture {
            r.source = picture
            r.texture = picture.flatMap { try? Renderer.loader.newTexture(cgImage: $0, options: [.generateMipmaps: true, .SRGB: false]) }
        }
        v.setNeedsDisplay()
    }

    final class Renderer: NSObject, MTKViewDelegate {
        private let lensForWarp = lensCollections[0].lenses[0]
        static let loader = MTKTextureLoader(device: GPU.shared.device)
        var source: CGImage?
        var texture: MTLTexture?
        var margin: CGFloat = 180
        var corner: CGFloat = 6
        var movement = FinderMovement()
        var live: LiveFrames?
        var depth: LiveDepth?
        /// The breathing shown, eased toward the lens's (a spring in Android).
        private var shownBreathe: Float = 1
        /// The field scaled about its centre by the breathing, kept inside the picture.
        static func breathed(_ r: SIMD4<Float>, _ k: Float) -> SIMD4<Float> {
            let w = min(r.z / k, 1), h = min(r.w / k, 1)
            let cx = r.x + r.z / 2, cy = r.y + r.w / 2
            return SIMD4(min(max(cx - w / 2, 0), 1 - w), min(max(cy - h / 2, 0), 1 - h), w, h)
        }
        private var prismShift: Float = 0
        private lazy var noDepth: MTLTexture = GPU.shared.texture(1, 1, .r32Float, usage: .shaderRead)
        private lazy var pipeline: MTLRenderPipelineState = {
            let gpu = GPU.shared
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = gpu.library.makeFunction(name: "eyepiece_vertex")
            d.fragmentFunction = gpu.library.makeFunction(name: "eyepiece_fragment")
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            return try! gpu.device.makeRenderPipelineState(descriptor: d)
        }()

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { view.setNeedsDisplay() }

        func draw(in view: MTKView) {
            guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let cb = GPU.shared.queue.makeCommandBuffer(), let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
            shownBreathe += (movement.breathe - shownBreathe) * 0.15
            if let tex = live?.texture ?? texture {
                let scale = view.drawableSize.width / max(view.bounds.width, 1)
                let m = Float(margin * scale)
                let w = Float(view.drawableSize.width), h = Float(view.drawableSize.height)
                let gw = w - 2 * m, gh = h - 2 * m
                // the shift lens's perspective, zoomed in so no corner falls outside (Optics.warp)
                var look = Look(lens: lensForWarp, fNumber: movement.fNumber, dispA: 0, dispB: 0, focusD: 0)
                look.keystone = movement.keystone; look.viewFocal = movement.focalMM / 36
                let (warp, warpFZ) = Optics.warp(look, Int(gw), Int(gh))
                // the tilt's live blur at the finder's size (Android Modifier.tiltBlur)
                let g = simd_length(movement.tiltD)
                let hd = hypot(gw / 2, gh / 2), f = movement.focalMM / 1000, longPx = max(gw, gh)
                let rPerD = 0.5 * (f / movement.fNumber) * f / 0.036 * longPx
                var p = EyeParams(inner: SIMD4(m, m, w - m, h - m), size: SIMD2(w, h), k: 0.018, ca: 0.0035,
                                  wall: Float(12 * scale), corner: Float(corner * scale), warp: warp, warpFZ: warpFZ,
                                  focus: movement.focus * SIMD2(gw, gh), dir: g > 1e-4 ? movement.tiltD / g : SIMD2(1, 0),
                                  dPerPx: g > 1e-4 ? g / hd : 0, rPerD: rPerD, maxR: longPx * 0.02, halfDof: 1.5 / max(rPerD, 1e-3),
                                  uvRect: Self.breathed(live?.texture != nil ? live!.uvRect : SIMD4(0, 0, 1, 1), shownBreathe))
                let ld = depth?.state
                let uvr = live?.uvRect ?? SIMD4(0, 0, 1, 1)
                let focusD: Float? = movement.focusM.map { $0.isInfinite ? (ld?.farD ?? 0) : 1 / $0 }
                    ?? ld?.disparity(atFrameX: uvr.x + movement.focus.x * uvr.z, y: uvr.y + movement.focus.y * uvr.w)
                p.focusD = focusD ?? 0
                p.soft = Float(0.9 * scale)                  // a focusing screen is a little soft
                p.fxAxes = movement.effects[0]; p.fxStar = movement.effects[1]; p.fxSpectral = movement.effects[2]
                p.fxGlow = movement.effects[3]; p.fxSoften = movement.effects[4]; p.fxVeil = movement.effects[5]
                if movement.dofPreview, let s = ld, focusD != nil {
                    p.hasDepth = 1; p.depthA = s.a; p.depthB = s.b
                }
                if let s = ld, let fd = focusD {
                    // the prism: the halves glide to the defocus at the centre, wide open, half a spot at most
                    p.prismR = min(gw, gh) * 0.044
                    p.prismC = SIMD2(gw / 2, gh / 2)
                    let rPerDOpen = 0.5 * (f / movement.maxAperture) * f / 0.036 * longPx
                    let target = min(max((fd - s.centreD) * rPerDOpen * 0.8, -0.6 * p.prismR), 0.6 * p.prismR)
                    prismShift += (target - prismShift) * 0.12
                    p.prismShift = prismShift
                    p.prisms = min(abs(prismShift) * 0.5, p.prismR * 0.12)
                }
                enc.setRenderPipelineState(pipeline)
                enc.setFragmentTexture(tex, index: 0)
                enc.setFragmentTexture(p.hasDepth > 0.5 ? ld?.texture : noDepth, index: 1)
                enc.setFragmentBytes(&p, length: MemoryLayout<EyeParams>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            enc.endEncoding()
            cb.present(drawable)
            cb.commit()
        }
    }
}
