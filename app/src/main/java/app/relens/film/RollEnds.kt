package app.relens.film

import android.graphics.Bitmap
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.random.Random

/**
 * The ends of a roll, as they come back from the lab.
 *  - The first frame: the leader was loaded in daylight, so light crept round the felt and
 *    fogged in from the canister's side: a warm red-orange-yellow glow (white on black-and-
 *    white film) washing in from one edge, uneven along it, sometimes faint, sometimes
 *    swallowing a third of the picture.
 *  - The tail: the last frame squeezed out past the box count, the film ran out under it. The
 *    picture stops part-way where the film ended (unexposed negative prints black), the edge
 *    slightly askew, and the tail near the spool tape fogged warm.
 * Applied to the 8-bit print (the DNG keeps the clean frame).
 */
object RollEnds {
    enum class Kind { None, FirstFrame, Tail }

    fun apply(bmp: Bitmap, kind: Kind, seed: Long, bw: Boolean) {
        if (kind == Kind.None) return
        val w = bmp.width; val h = bmp.height
        val rnd = Random(seed)
        val upright = h >= w
        // along: 0..1 down the film's length (the long side); across: 0..1 over its width
        val fromStart = rnd.nextBoolean()                    // which end the canister was at
        val reach = when (kind) {                           // how far the fog/cut reaches, along the film
            Kind.FirstFrame -> 0.10f + rnd.nextFloat().let { it * it } * 0.45f
            else -> 0.0f
        }
        val strength = when (kind) { Kind.FirstFrame -> 0.55f + rnd.nextFloat() * 0.45f; else -> 0.7f + rnd.nextFloat() * 0.3f }
        val cut = 0.38f + rnd.nextFloat() * 0.40f              // tail: where the film ended
        val skew = (rnd.nextFloat() - 0.5f) * 0.06f
        val ph = FloatArray(4) { rnd.nextFloat() * 6.283f }
        val fq = floatArrayOf(2.1f + rnd.nextFloat() * 2f, 5.3f + rnd.nextFloat() * 3f, 11f + rnd.nextFloat() * 5f, 0.7f + rnd.nextFloat())
        // the leak's colour by depth into it: deep red at its edge, orange, then a yellow-white core
        fun leakCol(t: Float, c: FloatArray) {
            if (bw) { c[0] = 1f; c[1] = 1f; c[2] = 1f; return }
            val k = min(1f, t)
            c[0] = 1f
            c[1] = 0.18f + 0.62f * k * k
            c[2] = 0.04f + 0.40f * k * k * k
        }
        // uneven along its edge: a few waves of light round the felt (worked out once across the film)
        val n = if (upright) w else h
        val waves = FloatArray(n) { i -> val across = i / n.toFloat()
            0.5f + 0.25f * sin(across * fq[0] * 6.283f + ph[0]) + 0.15f * sin(across * fq[1] * 6.283f + ph[1]) + 0.08f * sin(across * fq[2] * 6.283f + ph[2]) }
        val row = IntArray(w); val col = FloatArray(3)
        for (y in 0 until h) {
            bmp.getPixels(row, 0, w, 0, y, w, 1)
            for (x in 0 until w) {
                val along0 = if (upright) y / h.toFloat() else x / w.toFloat()
                val across = if (upright) x / w.toFloat() else y / h.toFloat()
                val along = if (fromStart) along0 else 1f - along0
                val wav = waves[if (upright) x else y]
                var fog: Float
                var black = 0f
                if (kind == Kind.FirstFrame) {
                    val d = along / max(0.02f, reach * (0.65f + 0.7f * wav))
                    fog = strength * exp(-d * d * 1.6f) + 0.06f * strength * exp(-along * 3f)
                } else {
                    // the film's end: past it, nothing was exposed; the last few mm fogged warm
                    val edge = 1f - cut + skew * (across - 0.5f)
                    val e = (along - edge) * 140f
                    black = (0.5f + 0.5f * e.coerceIn(-1f, 1f))
                    val d = abs(edge - along) / (0.10f + 0.10f * wav)
                    fog = if (along < edge) strength * exp(-d * d * 1.2f) else 0f
                }
                if (fog < 0.003f && black <= 0f) continue
                val c = row[x]
                var r = ((c shr 16) and 0xFF) / 255f; var g = ((c shr 8) and 0xFF) / 255f; var b = (c and 0xFF) / 255f
                if (fog > 0f) {
                    leakCol(fog * 1.2f, col)
                    val f = min(1f, fog)
                    r = 1f - (1f - r) * (1f - f * col[0]); g = 1f - (1f - g) * (1f - f * col[1]); b = 1f - (1f - b) * (1f - f * col[2])
                }
                if (black > 0f) { val k = 1f - black * 0.97f; r *= k; g *= k; b *= k }
                row[x] = (0xFF shl 24) or ((r * 255).toInt().coerceIn(0, 255) shl 16) or ((g * 255).toInt().coerceIn(0, 255) shl 8) or (b * 255).toInt().coerceIn(0, 255)
            }
            bmp.setPixels(row, 0, w, 0, y, w, 1)
        }
    }
}
