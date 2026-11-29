package app.relens.film

import android.graphics.Bitmap
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.min
import kotlin.random.Random

/**
 * The ends of a roll, as they come back from the lab.
 *  - The first frame, shot while the film was still being loaded: part of it is fogged right
 *    through: blown to white (a creamy white with a hot orange-red fringe on colour film), with
 *    a clean line where the light stopped. That line is either soft and hazy, or ragged like
 *    torn paper, by the roll; a faint haze spills a little past it.
 *  - The tail: the last frame squeezed out past the box count, the film ran out under it. The
 *    picture stops part-way (unexposed negative prints black) at an edge of the same kinds.
 * Applied to the print and to the DNG alike.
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

    /** Where on a frame the fog (or the film's end) lies: made once, read for the print and the DNG alike. */
    class Mask(val kind: Kind, val w: Int, val h: Int, seed: Long, val bw: Boolean, amount: Float) {
        private val upright = h >= w
        private val fromStart: Boolean
        private val reach: Float; private val slant: Float; private val soft: Float; private val haze: Float
        private val edge: FloatArray
        private val n = if (upright) w else h                // across the film
        init {
            val rnd = Random(seed)
            fromStart = rnd.nextBoolean()                     // which end of the frame the light (or the film's end) is at
            val torn = rnd.nextFloat() < 0.5f                 // the line: torn paper, or soft haze
            // shot the moment the film went in, the fog takes most of the frame; near the end of the loading, a sliver.
            // The tail keeps 40-80% of the picture.
            reach = if (kind == Kind.FirstFrame) 0.03f + amount.coerceIn(0f, 1f) * (0.32f + rnd.nextFloat() * 0.18f) else 0.22f + rnd.nextFloat() * 0.38f
            slant = (rnd.nextFloat() - 0.5f) * 0.04f
            val len = if (upright) h else w
            edge = if (torn) {
                val fine = ragged(n, rnd, 6, 18f); val coarse = ragged(n, rnd, 2, 3f)
                FloatArray(n) { coarse[it] * 0.025f + fine[it] * 0.012f }
            } else {
                val coarse = ragged(n, rnd, 3, 2.5f)
                FloatArray(n) { coarse[it] * 0.03f }
            }
            // the line itself: a few pixels torn, a soft blur of a few percent hazy
            // shot early in the loading, more light got round: a more diffuse line and more spill; late, a crisper one
            val early = if (kind == Kind.FirstFrame) amount.coerceIn(0f, 1f) else 0.5f
            soft = if (torn) 1.5f / len + 0.002f else (0.025f + rnd.nextFloat() * 0.04f) * (0.55f + 0.9f * early)
            haze = (0.05f + rnd.nextFloat() * 0.10f) * (0.6f + 0.8f * early)   // the faint spill past it
        }
        /** Into [out]: the fog's (or the cut's) strength 0..1 at (x, y), and the bare line's t (the fringe's colour). */
        fun at(x: Int, y: Int, out: FloatArray) {
            val a0 = if (upright) y / h.toFloat() else x / w.toFloat()
            val i = if (upright) x else y
            val along = if (fromStart) a0 else 1f - a0
            val inside = reach + edge[i] + slant * (i / n.toFloat() - 0.5f) - along
            val t = smooth(-soft, soft, inside)
            // the spill runs on under the fog too (cut off at the line, it left a step there)
            val spill = if (kind == Kind.FirstFrame) haze * exp(min(inside, 0f) / (soft + 0.05f)) else 0f
            out[0] = min(1f, t + spill); out[1] = t
        }
        /** The fog's colour at line-strength [t]: a creamy white core, its fringe through yellow and orange to red. */
        fun colour(t: Float, c: FloatArray) {
            if (bw) { c[0] = 1f; c[1] = 1f; c[2] = 1f } else { c[0] = 1f; c[1] = 0.30f + 0.68f * t * t; c[2] = 0.08f + 0.82f * t * t * t }
        }
        /** Applies it to one linear RGB(A) float pixel at [o] (the DNG: the fog is blown, a little past diffuse white). */
        fun applyLinear(x: Int, y: Int, px: java.nio.FloatBuffer, o: Int, tmp: FloatArray, col: FloatArray) {
            at(x, y, tmp); val f = tmp[0]
            if (f < 0.002f) return
            if (kind == Kind.FirstFrame) {
                colour(tmp[1], col)
                for (c in 0..2) { val v = px.get(o + c); px.put(o + c, v + f * (col[c] * 1.6f - v).coerceAtLeast(0f)) }
            } else for (c in 0..2) px.put(o + c, px.get(o + c) * (1f - f * 0.97f))
        }
    }

    fun apply(bmp: Bitmap, kind: Kind, seed: Long, bw: Boolean, amount: Float = 1f) {
        if (kind == Kind.None) return
        val w = bmp.width; val h = bmp.height
        val m = Mask(kind, w, h, seed, bw, amount)
        val row = IntArray(w); val tmp = FloatArray(2); val col = FloatArray(3)
        for (y in 0 until h) {
            bmp.getPixels(row, 0, w, 0, y, w, 1)
            for (x in 0 until w) {
                m.at(x, y, tmp); val f = tmp[0]
                if (f < 0.002f) continue
                val c = row[x]
                var r = ((c shr 16) and 0xFF) / 255f; var g = ((c shr 8) and 0xFF) / 255f; var b = (c and 0xFF) / 255f
                if (kind == Kind.FirstFrame) {
                    m.colour(tmp[1], col)
                    r = 1f - (1f - r) * (1f - f * col[0]); g = 1f - (1f - g) * (1f - f * col[1]); b = 1f - (1f - b) * (1f - f * col[2])
                } else {
                    val k = 1f - f * 0.97f
                    r *= k; g *= k; b *= k
                }
                row[x] = (0xFF shl 24) or ((r * 255).toInt().coerceIn(0, 255) shl 16) or ((g * 255).toInt().coerceIn(0, 255) shl 8) or (b * 255).toInt().coerceIn(0, 255)
            }
            bmp.setPixels(row, 0, w, 0, y, w, 1)
        }
    }

    internal fun smooth(a: Float, b: Float, x: Float): Float { val t = ((x - a) / (b - a)).coerceIn(0f, 1f); return t * t * (3 - 2 * t) }
}
