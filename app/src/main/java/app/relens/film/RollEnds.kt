package app.relens.film

import android.graphics.Bitmap
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.min
import kotlin.random.Random

/**
 * The ends of a roll, as they come back from the lab.
 *  - The first frame: the leader was loaded in daylight, so part of the frame is fogged right
 *    through: blown to white (a creamy white with a hot orange-red fringe on colour film), with
 *    a clean line where the light stopped. That line is either soft and hazy, or ragged like
 *    torn paper, by the roll; a faint haze spills a little past it.
 *  - The tail: the last frame squeezed out past the box count, the film ran out under it. The
 *    picture stops part-way (unexposed negative prints black) at an edge of the same kinds.
 * Applied to the 8-bit print (the DNG keeps the clean frame).
 */
object RollEnds {
    enum class Kind { None, FirstFrame, Tail }

    /** 1D value noise in octaves: the torn edge's raggedness, fine to coarse. */
    private fun ragged(n: Int, rnd: Random, octaves: Int, base: Float): FloatArray {
        val out = FloatArray(n)
        var amp = 1f; var freq = base; var norm = 0f
        repeat(octaves) {
            val cells = (freq.toInt() + 2)
            val lat = FloatArray(cells + 1) { rnd.nextFloat() * 2f - 1f }
            for (i in 0 until n) {
                val p = i / n.toFloat() * freq; val k = floor(p).toInt(); val f = p - k
                val s = f * f * (3 - 2 * f)
                out[i] += amp * (lat[k] + (lat[k + 1] - lat[k]) * s)
            }
            norm += amp; amp *= 0.55f; freq *= 2.1f
        }
        for (i in 0 until n) out[i] /= norm
        return out
    }

    fun apply(bmp: Bitmap, kind: Kind, seed: Long, bw: Boolean) {
        if (kind == Kind.None) return
        val w = bmp.width; val h = bmp.height
        val rnd = Random(seed)
        val upright = h >= w
        val fromStart = rnd.nextBoolean()                    // which end of the frame the light (or the film's end) is at
        val torn = rnd.nextFloat() < 0.5f                    // the line: torn paper, or soft haze
        // how far in, along the film: the fog takes a sliver to nearly half; the tail keeps 40-80%
        val reach = if (kind == Kind.FirstFrame) 0.04f + rnd.nextFloat().let { it * it } * 0.38f else 0.22f + rnd.nextFloat() * 0.38f
        val slant = (rnd.nextFloat() - 0.5f) * 0.04f
        val n = if (upright) w else h                        // across the film
        val len = if (upright) h else w                      // along it
        // the line's wander across the film, in fractions of the frame's length
        val edge = if (torn) {
            val fine = ragged(n, rnd, 6, 18f); val coarse = ragged(n, rnd, 2, 3f)
            FloatArray(n) { coarse[it] * 0.025f + fine[it] * 0.012f }
        } else {
            val coarse = ragged(n, rnd, 3, 2.5f)
            FloatArray(n) { coarse[it] * 0.03f }
        }
        // the width of the line itself: a few pixels torn, a soft blur of a few percent hazy
        val soft = if (torn) 1.5f / len + 0.002f else 0.025f + rnd.nextFloat() * 0.04f
        val haze = 0.05f + rnd.nextFloat() * 0.10f            // the faint spill past it
        val row = IntArray(w)
        for (y in 0 until h) {
            bmp.getPixels(row, 0, w, 0, y, w, 1)
            for (x in 0 until w) {
                val a0 = if (upright) y / h.toFloat() else x / w.toFloat()
                val i = if (upright) x else y
                val along = if (fromStart) a0 else 1f - a0
                val across = i / n.toFloat()
                // inside > 0: how far into the fogged (or film-less) part
                val inside = reach + edge[i] + slant * (across - 0.5f) - along
                val t = smooth(-soft, soft, inside)
                val spill = if (inside < 0f) haze * exp(inside / (soft + 0.05f)) else 0f
                if (t < 0.002f && spill < 0.002f) continue
                val c = row[x]
                var r = ((c shr 16) and 0xFF) / 255f; var g = ((c shr 8) and 0xFF) / 255f; var b = (c and 0xFF) / 255f
                if (kind == Kind.FirstFrame) {
                    val f = min(1f, t + spill)
                    // colour: the fogged core a creamy white, its fringe through yellow and orange to red
                    val cr: Float; val cg: Float; val cb: Float
                    if (bw) { cr = 1f; cg = 1f; cb = 1f } else {
                        val k = t
                        cr = 1f; cg = 0.30f + 0.68f * k * k; cb = 0.08f + 0.82f * k * k * k
                    }
                    r = 1f - (1f - r) * (1f - f * cr); g = 1f - (1f - g) * (1f - f * cg); b = 1f - (1f - b) * (1f - f * cb)
                } else {
                    val k = 1f - t * 0.97f
                    r *= k; g *= k; b *= k
                }
                row[x] = (0xFF shl 24) or ((r * 255).toInt().coerceIn(0, 255) shl 16) or ((g * 255).toInt().coerceIn(0, 255) shl 8) or (b * 255).toInt().coerceIn(0, 255)
            }
            bmp.setPixels(row, 0, w, 0, y, w, 1)
        }
    }

    private fun smooth(a: Float, b: Float, x: Float): Float { val t = ((x - a) / (b - a)).coerceIn(0f, 1f); return t * t * (3 - 2 * t) }
}
