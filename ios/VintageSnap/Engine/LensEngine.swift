import Metal
import simd

// Mirrors of the parameter structs in Lens.metal.
private struct LinearizeParams { var srcRect: SIMD4<Float>; var warp: SIMD4<Float>; var warpFZ: SIMD2<Float>; var gain: Float; var highlight: Float; var srcLinear: Int32 }
private struct CocParams { var dispToD: SIMD2<Float>; var tiltD: SIMD2<Float>; var axis: SIMD2<Float>; var focusD: Float; var cocPerD: Float; var maxCoc: Float; var baseCoc: Float; var pointBoost: Float; var halfDiag: Float }
private struct DilateParams { var dir: SIMD2<Int32>; var radius: Int32 }
private struct FilterParams { var colour: SIMD4<Float>; var star: SIMD4<Float>; var glow: SIMD4<Float>; var offset: SIMD2<Int32> }
private struct PrintParams { var axis: SIMD2<Float>; var exposure: Float; var vignette: Float; var lateralCA: Float; var halfDiag: Float; var seed: UInt32 }
private struct GatherParams { var lens: SIMD4<Float>; var lens2: SIMD2<Float>; var axis: SIMD2<Float>; var offset: SIMD2<Int32>; var n: Int32; var maxLevel: Float; var levelBias: Float; var halfDiag: Float; var hasPlate: Int32 }

/// What a development gives: the print (display-referred, the film's look), the relensed
/// picture before the film (scene-linear, the DNG's), and the picture right after the gather.
struct Developed {
    let print: MTLTexture
    let linear: MTLTexture
    let gathered: MTLTexture
}

/// The GPU lens (Android engine/LensEngine.kt): picture + low-res disparity in, the print out:
/// lens blur, the filter, the film (flare comes next).
final class LensEngine {
    /// What lies behind the foreground (a parallax capture's background plate, at the depth map's
    /// size: linear rgb, alpha how far behind), for the blur's edges; nil without one.
    var plate: MTLTexture?
    private(set) var timings: [(String, Double)] = []
    /// The full-resolution disparity of the last development (for the depth view).
    private(set) var lastDisp: MTLTexture?
    /// The work texture of the last development (rgb + signed blur radius), for checks.
    private(set) var lastWork: MTLTexture?
    /// Lights found beforehand over a larger frame (the camera's uncropped one), in this frame's pixels.
    var extraLights: [LightSource]?
    /// The lights the last development flared.
    private(set) var lights: [LightSource] = []

    func develop(src: MTLTexture, dispLo: DepthMap, guide: Picture8, w: Int, h: Int, look: Look) -> Developed {
        let gpu = GPU.shared
        timings = []
        func timed<T>(_ name: String, _ body: () -> T) -> T {
            let t0 = Date(); print("[lens] \(name)…"); let r = body(); timings.append((name, Date().timeIntervalSince(t0) * 1000)); return r
        }
        let levels = min(7, Int(floor(log2(Float(max(w, h))))) + 1)
        let lin = gpu.texture(w, h, .rgba16Float)
        let work = gpu.texture(w, h, .rgba16Float, levels: levels)
        let tw = (w + 15) / 16, th = (h + 15) / 16
        let tilesA = gpu.texture(tw, th, .r32Float), tilesB = gpu.texture(tw, th, .r32Float)
        let axis = SIMD2<Float>(Float(w) / 2, Float(h) / 2)
        let halfDiag = hypot(Float(w) / 2, Float(h) / 2)
        let (warp, warpFZ) = Optics.warp(look, w, h)

        timed("linearize") {
            var p = LinearizeParams(srcRect: look.srcRect, warp: warp, warpFZ: warpFZ, gain: look.exposure, highlight: 0,
                                    srcLinear: look.srcLinear ? 1 : 0)
            run { enc in
                enc.setTexture(src, index: 0); enc.setTexture(lin, index: 1)
                enc.setBytes(&p, length: MemoryLayout<LinearizeParams>.stride, index: 0)
                gpu.dispatch(enc, gpu.kernel("linearize"), w, h)
            }
        }
        let disp = timed("depth upsample + edge snap") {
            DepthEdges.upsample(dispLo, guide: guide, src: lin, warp: warp, warpFZ: warpFZ)
        }
        lastDisp = disp
        let maxCoc = Float(h) * 0.08
        timed("coc") {
            let lens = look.lens
            var p = CocParams(dispToD: SIMD2(look.dispA, look.dispB), tiltD: look.tiltD, axis: axis, focusD: look.focusD,
                              cocPerD: Optics.cocRadiusPxPerDioptre(lens: lens, fNumber: look.fNumber, focusM: look.focusM,
                                                                    longPx: max(w, h), viewFocalMM: look.viewFocal * 36),
                              maxCoc: maxCoc,
                              baseCoc: lens.isPinhole ? Optics.pinholeRadiusPx(lens: lens, longPx: max(w, h), viewFocalMM: look.viewFocal * 36) : 0,
                              pointBoost: look.pointBoost, halfDiag: halfDiag)
            run { enc in
                enc.setTexture(lin, index: 0); enc.setTexture(disp, index: 1); enc.setTexture(work, index: 2)
                enc.setBytes(&p, length: MemoryLayout<CocParams>.stride, index: 0)
                gpu.dispatch(enc, gpu.kernel("coc"), w, h)
            }
        }
        timed("mips") {
            let cb = gpu.queue.makeCommandBuffer()!
            let b = cb.makeBlitCommandEncoder()!
            b.generateMipmaps(for: work)
            b.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        }
        timed("tiles + dilate") {
            run { enc in
                enc.setTexture(work, index: 0); enc.setTexture(tilesA, index: 1)
                gpu.dispatch(enc, gpu.kernel("tiles"), tw, th)
                let radius = Int32(ceil(maxCoc / 16)) + 1
                var dx = DilateParams(dir: SIMD2(1, 0), radius: radius)
                enc.setTexture(tilesA, index: 0); enc.setTexture(tilesB, index: 1)
                enc.setBytes(&dx, length: MemoryLayout<DilateParams>.stride, index: 0)
                gpu.dispatch(enc, gpu.kernel("dilate"), tw, th)
                var dy = DilateParams(dir: SIMD2(0, 1), radius: radius)
                enc.setTexture(tilesB, index: 0); enc.setTexture(tilesA, index: 1)
                enc.setBytes(&dy, length: MemoryLayout<DilateParams>.stride, index: 0)
                gpu.dispatch(enc, gpu.kernel("dilate"), tw, th)
            }
        }
        let n = min(256, look.samples)
        let gathered = gpu.texture(w, h, .rgba16Float)
        timed("gather blur (N=\(n))") {
            var pat = Optics.gatherPattern(n, lens: look.lens)
            let l = look.lens
            // In strips of ~1.5 MP, each its own command buffer (a phone GPU's watchdog).
            let rows = max(64, (1_500_000 / w) / 8 * 8)
            var y = 0
            while y < h {
                var p = GatherParams(lens: SIMD4(Float(l.blades), l.bladeRotation, l.catsEye, l.soapBubble),
                                     lens2: SIMD2(l.obstruction, l.maxAperture / look.fNumber), axis: axis,
                                     offset: SIMD2(0, Int32(y)), n: Int32(n), maxLevel: Float(levels - 1),
                                     levelBias: look.levelBias, halfDiag: halfDiag, hasPlate: plate != nil ? 1 : 0)
                let strip = min(rows, h - y)
                run { enc in
                    enc.setTexture(work, index: 0); enc.setTexture(tilesA, index: 1); enc.setTexture(plate ?? work, index: 2)
                    enc.setTexture(gathered, index: 3)
                    enc.setBytes(&pat, length: MemoryLayout<SIMD4<Float>>.stride * n, index: 0)
                    enc.setBytes(&p, length: MemoryLayout<GatherParams>.stride, index: 1)
                    gpu.dispatch(enc, gpu.kernel("gather"), w, strip)
                }
                y += rows
            }
        }
        let out = gpu.texture(w, h, .rgba16Float)
        timed("smooth") {
            var off = SIMD2<Int32>(0, 0)
            run { enc in
                enc.setTexture(gathered, index: 0); enc.setTexture(work, index: 1); enc.setTexture(out, index: 2)
                enc.setBytes(&off, length: 8, index: 0)
                gpu.dispatch(enc, gpu.kernel("smooth"), w, h)
            }
        }
        lastWork = work
        var cur = out
        lights = []
        if look.flare && (look.lens.flareBoost > 0 || look.lens.leak > 0) {
            timed("lights + flare") {
                // Found over the camera's whole frame when there is one (lights just off the picture too).
                lights = extraLights.map { Array($0.sorted { $0.luma > $1.luma }.prefix(Flare.maxLights)) }
                    ?? Flare.find(in: work, threshold: 0.9)
                var rows = Flare.rows(lights, w: w, h: h, lens: look.lens, fNumber: look.fNumber, filter: look.filter,
                                      tiltDeg: look.tiltDeg, gain: look.flareGain, sceneKey: look.sceneKey)
                if !lights.isEmpty || look.lens.leak > 0 {
                    let fo = gpu.texture(w, h, .rgba16Float)
                    let stripRows = max(64, (1_000_000 / w) / 8 * 8)
                    var y = 0
                    while y < h {
                        var off = SIMD2<Int32>(0, Int32(y))
                        let strip = min(stripRows, h - y)
                        let input = cur
                        run { enc in
                            enc.setTexture(input, index: 0); enc.setTexture(work, index: 1); enc.setTexture(fo, index: 2)
                            enc.setBytes(&rows, length: MemoryLayout<SIMD4<Float>>.stride * rows.count, index: 0)
                            enc.setBytes(&off, length: 8, index: 1)
                            gpu.dispatch(enc, gpu.kernel("flare"), w, strip)
                        }
                        y += stripRows
                    }
                    cur = fo
                }
            }
        }
        let fl = look.filter
        if fl.group != "none" {
            timed("filter") {
                let fo = gpu.texture(w, h, .rgba16Float)
                let tl = max(simd_dot(fl.transmission, SIMD3<Float>(0.2126, 0.7152, 0.0722)), 1e-4)
                var p = FilterParams(colour: SIMD4(fl.transmission / tl, 0),
                                     star: SIMD4(Float(fl.starPoints), fl.starStrength, fl.spectral ? 1 : 0, 0.35),
                                     glow: SIMD4(fl.glow, fl.soften, fl.veil, 0.9), offset: SIMD2(0, 0))
                run { enc in
                    enc.setTexture(cur, index: 0); enc.setTexture(fo, index: 1)
                    enc.setBytes(&p, length: MemoryLayout<FilterParams>.stride, index: 0)
                    gpu.dispatch(enc, gpu.kernel("lens_filter"), w, h)
                }
                cur = fo
            }
        }
        let open = look.lens.maxAperture / look.fNumber
        var pp = PrintParams(axis: axis, exposure: 1, vignette: look.lens.vignette * pow(open, 1.5),
                             lateralCA: look.lens.lateralCA, halfDiag: halfDiag, seed: 1234)
        // the print in high dynamic range (the DNG): the same stock, seed and halation pattern as the print
        var film = look.stock.developedForPrint(push: look.push, reciprocity: look.reciprocity).packed
        var vogel = Self.vogel32
        let linearOut = gpu.texture(w, h, .rgba16Float)
        timed("linear") {
            run { enc in
                enc.setTexture(cur, index: 0); enc.setTexture(linearOut, index: 1)
                enc.setBytes(&pp, length: MemoryLayout<PrintParams>.stride, index: 0)
                enc.setBytes(&film, length: MemoryLayout<SIMD4<Float>>.stride * film.count, index: 1)
                enc.setBytes(&vogel, length: MemoryLayout<SIMD4<Float>>.stride * 32, index: 2)
                gpu.dispatch(enc, gpu.kernel("linear_out"), w, h)
            }
        }
        let printTex = gpu.texture(w, h, .rgba16Float)
        timed("film develop") {
            run { enc in
                enc.setTexture(cur, index: 0); enc.setTexture(printTex, index: 1)
                enc.setBytes(&pp, length: MemoryLayout<PrintParams>.stride, index: 0)
                enc.setBytes(&film, length: MemoryLayout<SIMD4<Float>>.stride * film.count, index: 1)
                enc.setBytes(&vogel, length: MemoryLayout<SIMD4<Float>>.stride * 32, index: 2)
                gpu.dispatch(enc, gpu.kernel("film_develop"), w, h)
            }
        }
        return Developed(print: printTex, linear: linearOut, gathered: out)
    }

    /// 32 Vogel points over the unit disc (halation's taps).
    static let vogel32: [SIMD4<Float>] = (0..<32).map { k in
        let r = ((Float(k) + 0.5) / 32).squareRoot(), th = Float(k) * 2.39996323
        return SIMD4(r * cos(th), r * sin(th), 0, 0)
    }

    /// One compute encoder in its own command buffer, waited for (each pass timed apart).
    private func run(_ body: (MTLComputeCommandEncoder) -> Void) {
        let cb = GPU.shared.queue.makeCommandBuffer()!
        let enc = cb.makeComputeCommandEncoder()!
        body(enc)
        enc.endEncoding(); cb.commit(); cb.waitUntilCompleted()
    }
}
