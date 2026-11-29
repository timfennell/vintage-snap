import Foundation
import simd

/// The ends of a roll, as they come back from the lab (Android 0.1.22 RollEnds):
///  - the first frame, shot while the film was still being loaded: part of it fogged right through,
///    blown to white (a creamy white with a hot orange-red fringe on colour film), with a clean line
///    where the light stopped: soft and hazy, or ragged like torn paper, by the roll; a faint haze
///    spills a little past it;
///  - the tail: the last frame squeezed out past the box count, the film ran out under it: the
///    picture stops part-way (unexposed negative prints black) at an edge of the same kinds.
/// One mask per frame, read for the print and for the DNG alike.
enum RollEnds {
    enum Kind { case none, firstFrame, tail }

    private struct Rng {
        var s: UInt64
        init(_ seed: Int64) { s = UInt64(bitPattern: seed) &* 0x9E3779B97F4A7C15 &+ 0x2545F4914F6CDD1D }
        mutating func f() -> Float { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Float(s >> 40) / Float(1 << 24) }
    }

    /// 1D value noise in octaves: the torn edge's raggedness, fine to coarse.
    private static func ragged(_ n: Int, _ rnd: inout Rng, octaves: Int, base: Float) -> [Float] {
        var out = [Float](repeating: 0, count: n)
        var amp: Float = 1, freq = base, norm: Float = 0
        for _ in 0..<octaves {
            let cells = Int(freq) + 2
            let lat = (0...cells).map { _ in rnd.f() * 2 - 1 }
            for i in 0..<n {
                let p = Float(i) / Float(n) * freq, k = Int(floor(p)), f = p - Float(k)
                let s = f * f * (3 - 2 * f)
                out[i] += amp * (lat[k] + (lat[k + 1] - lat[k]) * s)
            }
            norm += amp; amp *= 0.55; freq *= 2.1
        }
        return out.map { $0 / norm }
    }

    private static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }

    /// Where on a frame the fog (or the film's end) lies: made once, read for the print and the DNG.
    struct Mask {
        let kind: Kind, w: Int, h: Int, bw: Bool
        private let upright: Bool, fromStart: Bool
        private let reach: Float, slant: Float, soft: Float, haze: Float
        private let edge: [Float]
        private let n: Int

        /// `amount` (the first frame): how much of the loading was left at the shutter, 0...1.
        init(kind: Kind, w: Int, h: Int, seed: Int64, bw: Bool, amount: Float) {
            self.kind = kind; self.w = w; self.h = h; self.bw = bw
            upright = h >= w
            n = upright ? w : h
            var rnd = Rng(seed)
            fromStart = rnd.f() < 0.5                          // which end of the frame the light (or the film's end) is at
            let torn = rnd.f() < 0.5                           // the line: torn paper, or soft haze
            // shot the moment the film went in, the fog takes most of the frame; near the end of the
            // loading, a sliver. The tail keeps 40-80% of the picture.
            reach = kind == .firstFrame ? 0.03 + min(max(amount, 0), 1) * (0.32 + rnd.f() * 0.18) : 0.22 + rnd.f() * 0.38
            slant = (rnd.f() - 0.5) * 0.04
            let len = upright ? h : w
            if torn {
                let fine = RollEnds.ragged(n, &rnd, octaves: 6, base: 18), coarse = RollEnds.ragged(n, &rnd, octaves: 2, base: 3)
                edge = (0..<n).map { coarse[$0] * 0.025 + fine[$0] * 0.012 }
            } else {
                let coarse = RollEnds.ragged(n, &rnd, octaves: 3, base: 2.5)
                edge = coarse.map { $0 * 0.03 }
            }
            // the line itself: a few pixels torn, a soft blur of a few percent hazy; the loading's
            // timing shapes it (Android 0.1.23): shot early, a wider, hazier edge
            let early: Float = kind == .firstFrame ? min(max(amount, 0), 1) : 0.5
            soft = torn ? 1.5 / Float(len) + 0.002 : (0.025 + rnd.f() * 0.04) * (0.55 + 0.9 * early)
            haze = (0.05 + rnd.f() * 0.10) * (0.6 + 0.8 * early)   // the faint spill past it
        }

        /// The fog's (or the cut's) strength 0...1 at (x, y), and the bare line's t (the fringe's colour).
        func at(_ x: Int, _ y: Int) -> (f: Float, t: Float) {
            let a0 = upright ? Float(y) / Float(h) : Float(x) / Float(w)
            let i = upright ? x : y
            let along = fromStart ? a0 : 1 - a0
            let inside = reach + edge[i] + slant * (Float(i) / Float(n) - 0.5) - along
            let t = RollEnds.smooth(-soft, soft, inside)
            // the spill runs on under the fog too, so the gradient has no step at the line (Android 6dd4dd0)
            let spill: Float = kind == .firstFrame ? haze * exp(min(inside, 0) / (soft + 0.05)) : 0
            return (min(1, t + spill), t)
        }

        /// The fog's colour at line strength t: a creamy white core, its fringe through yellow and orange to red.
        func colour(_ t: Float) -> SIMD3<Float> { bw ? SIMD3(1, 1, 1) : SIMD3(1, 0.30 + 0.68 * t * t, 0.08 + 0.82 * t * t * t) }

        /// The print (RGBA8, w x h): the fog screen-blended in, or the tail's black.
        func apply(_ px: inout [UInt8]) {
            if kind == .none { return }
            for y in 0..<h { for x in 0..<w {
                let (f, t) = at(x, y)
                if f < 0.002 { continue }
                let i = (y * w + x) * 4
                var c = SIMD3(Float(px[i]), Float(px[i + 1]), Float(px[i + 2])) / 255
                if kind == .firstFrame { c = 1 - (1 - c) * (1 - f * colour(t)) } else { c *= 1 - f * 0.97 }
                px[i] = UInt8(min(max(c.x * 255, 0), 255)); px[i + 1] = UInt8(min(max(c.y * 255, 0), 255)); px[i + 2] = UInt8(min(max(c.z * 255, 0), 255))
            } }
        }

        /// One linear pixel of the DNG: the fog blown a little past diffuse white, or the tail's black.
        func applyLinear(_ x: Int, _ y: Int, _ v: inout SIMD3<Float>) {
            let (f, t) = at(x, y)
            if f < 0.002 { return }
            if kind == .firstFrame { v += f * simd_max(colour(t) * 1.6 - v, SIMD3(0, 0, 0)) } else { v *= 1 - f * 0.97 }
        }
    }
}
