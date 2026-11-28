import Foundation
import simd

extension FilmStock {
    /// The stock as the lab develops it (Android 0.1.4 FilmStock.developed): pushing or pulling
    /// changes the look, not only the exposure, and reciprocity failure (stops past 1/4 s,
    /// capped at 3) steepens the curve and drifts a colour film's balance. VC's own
    /// `developed(push:)` is the game's; this is the phone app's, kept apart from the vendored file.
    func developedForPrint(push p: Int, reciprocity: Float = 0) -> FilmStock {
        let x = Float(p)
        var s = self
        if p > 0 {
            s.contrast *= 1 + 0.15 * x; s.toe *= 1 + 0.30 * x; s.shoulder *= 1 + 0.10 * x
            s.grain *= 1 + 0.35 * x; s.grainSize *= 1 + 0.12 * x; s.blackLift += 0.008 * x; s.saturation *= 1 + 0.06 * x
        } else if p < 0 {
            s.contrast *= 1 + 0.09 * x; s.toe *= 1 + 0.18 * x; s.shoulder *= 1 + 0.06 * x
            s.grain *= 1 + 0.20 * x; s.grainSize *= 1 + 0.08 * x; s.saturation *= 1 + 0.06 * x
        }
        let r = min(max(reciprocity, 0), 3)
        if r > 0 {
            let cast: SIMD3<Float> = blackAndWhite || falseColourIR ? .zero
                : (inspiredBy.contains("slide") ? SIMD3(-0.03, 0.02, 0.01) : SIMD3(0.01, -0.025, 0.02))
            s.contrast *= 1 + 0.07 * r
            s.toe *= 1 + 0.10 * r
            s.balance *= 1 + cast * r
        }
        return s
    }
}
