package app.relens.camera

import android.media.Image
import app.relens.Trace
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs

/**
 * A burst of RAW frames merged into one negative, in the Bayer domain, before demosaicing:
 * the noise averages down (four frames: about half the noise, a stop cleaner shadows) while
 * the picture stays the first frame's.
 *
 *  - Each extra frame is aligned to the first by a whole shift found on a small grey copy
 *    (2x2 photosites binned, then a quarter of that), coarse then fine; the shift is kept to
 *    an even number of photosites so the colour pattern stays in register.
 *  - In tiles of 32 photosites, an extra frame that disagrees with the first by more than its
 *    noise could explain (something moved: a hand, a cat) is left out there, so nothing ghosts.
 *  - The sum is written back as the negative. When the white level times the number of frames
 *    still fits 16 bits (a 10-bit sensor's does), the sum is kept as it is, with the black and
 *    white levels scaled to match, so no precision is lost to rounding.
 */
object RawMerge {
    /** The photosites of a RAW_SENSOR image, packed row after row (a copy: the image can go back). */
    fun copy(img: Image): ShortArray {
        val w = img.width; val h = img.height
        val p = img.planes[0]
        val src = p.buffer.duplicate().order(ByteOrder.LITTLE_ENDIAN)
        val out = ShortArray(w * h)
        val row = ShortArray(w)
        for (y in 0 until h) {
            src.position(y * p.rowStride)
            src.asShortBuffer().get(row, 0, w)
            System.arraycopy(row, 0, out, y * w, w)
        }
        return out
    }

    /** A frame's photosites binned 2 x 2 (black taken off): a grey picture for alignment. */
    internal fun binnedOf(a: ShortArray, w: Int, h: Int, black: Float): FloatArray {
        val bw = w / 2; val bh = h / 2
        val o = FloatArray(bw * bh)
        for (y in 0 until bh) { val r0 = 2 * y * w; val r1 = r0 + w
            for (x in 0 until bw) { val i = 2 * x
                o[y * bw + x] = ((a[r0 + i].toInt() and 0xFFFF) + (a[r0 + i + 1].toInt() and 0xFFFF) +
                    (a[r1 + i].toInt() and 0xFFFF) + (a[r1 + i + 1].toInt() and 0xFFFF) - 4 * black)
            } }
        return o
    }

    /** Merges [extras] into the negative at [bin] / [json]; returns how many frames went in. */
    fun merge(bin: File, json: File, extras: List<ShortArray>, w: Int, h: Int, burst: File? = null, crop: Float = 1f): Int {
        if (extras.isEmpty()) return 1
        val t0 = System.currentTimeMillis()
        val meta = JSONObject(json.readText())
        val bytes = ByteBuffer.wrap(bin.readBytes()).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
        val ref = ShortArray(w * h).also { bytes.get(it) }
        val blackArr = meta.getJSONArray("black")
        val black = (0 until 4).sumOf { blackArr.getDouble(it) }.toFloat() / 4f
        val white = meta.getDouble("white").toFloat()
        val range = maxOf(white - black, 1f)

        val bw = w / 2; val bh = h / 2
        fun binned(a: ShortArray): FloatArray {
            val o = FloatArray(bw * bh)
            for (y in 0 until bh) { val r0 = 2 * y * w; val r1 = r0 + w
                for (x in 0 until bw) {
                    val i = 2 * x
                    o[y * bw + x] = ((a[r0 + i].toInt() and 0xFFFF) + (a[r0 + i + 1].toInt() and 0xFFFF) +
                        (a[r1 + i].toInt() and 0xFFFF) + (a[r1 + i + 1].toInt() and 0xFFFF) - 4 * black)
                }
            }
            return o
        }
        val cw = bw / 4; val ch = bh / 4
        fun coarse(b: FloatArray): FloatArray {
            val o = FloatArray(cw * ch)
            for (y in 0 until ch) for (x in 0 until cw) {
                var s = 0f
                for (dy in 0 until 4) for (dx in 0 until 4) s += b[(4 * y + dy) * bw + 4 * x + dx]
                o[y * cw + x] = s
            }
            return o
        }
        fun sad(a: FloatArray, b: FloatArray, aw: Int, ah: Int, sx: Int, sy: Int, step: Int, margin: Int): Float {
            var s = 0f; var n = 0
            var y = margin
            while (y < ah - margin) {
                var x = margin
                while (x < aw - margin) {
                    s += abs(a[y * aw + x] - b[(y + sy) * aw + (x + sx)]); n++
                    x += step
                }
                y += step
            }
            return s / maxOf(n, 1)
        }
        fun ssd(a: FloatArray, b: FloatArray, aw: Int, ah: Int, sx: Int, sy: Int, step: Int, margin: Int): Float {
            var s = 0f; var n = 0
            var y = margin
            while (y < ah - margin) {
                var x = margin
                while (x < aw - margin) { val d = a[y * aw + x] - b[(y + sy) * aw + (x + sx)]; s += d * d; n++; x += step }
                y += step
            }
            return s / maxOf(n, 1)
        }
        // For the super-resolution merge (RawSuperRes): each kept frame saved beside the negative
        // with where it sits to a fraction of a photosite, and its tile weights.
        val burstFrames = JSONArray()
        if (burst != null) {
            File(burst.path + ".f0.raw16").writeBytes(ByteBuffer.allocate(w * h * 2).order(ByteOrder.LITTLE_ENDIAN).also { b -> for (v in ref) b.putShort(v) }.array())
            burstFrames.put(JSONObject().put("file", burst.name + ".f0.raw16").put("dx", 0.0).put("dy", 0.0))
        }
        val refB = binned(ref); val refC = coarse(refB)
        val sum = IntArray(w * h) { ref[it].toInt() and 0xFFFF }
        var used = 1
        val tile = 32
        for ((k, ex) in extras.withIndex()) {
            val exB = binned(ex); val exC = coarse(exB)
            // where the frame sits against the first: coarse (up to 12 cells, ~96 photosites), then fine
            var bx = 0; var by = 0; var best = Float.MAX_VALUE
            for (sy in -12..12) for (sx in -12..12) {
                val v = sad(refC, exC, cw, ch, sx, sy, 2, 13); if (v < best) { best = v; bx = sx; by = sy }
            }
            var fx = bx * 4; var fy = by * 4; best = Float.MAX_VALUE
            val cx = fx; val cy = fy
            for (sy in cy - 4..cy + 4) for (sx in cx - 4..cx + 4) {
                val v = sad(refB, exB, bw, bh, sx, sy, 6, 60); if (v < best) { best = v; fx = sx; fy = sy }
            }
            val ox = 2 * fx; val oy = 2 * fy                       // even: the colour pattern stays in register
            // the shift to a fraction: a parabola through the match's error either side, each way
            fun para(m: Float, z: Float, p: Float): Float { val d = m - 2 * z + p; return if (d > 1e-6f) ((m - p) / (2 * d)).coerceIn(-0.5f, 0.5f) else 0f }
            val s0 = ssd(refB, exB, bw, bh, fx, fy, 3, 60)
            val subX = para(ssd(refB, exB, bw, bh, fx - 1, fy, 3, 60), s0, ssd(refB, exB, bw, bh, fx + 1, fy, 3, 60))
            val subY = para(ssd(refB, exB, bw, bh, fx, fy - 1, 3, 60), s0, ssd(refB, exB, bw, bh, fx, fy + 1, 3, 60))
            // tile by tile: how well it agrees with the first frame (1 agrees .. 0 moved there)
            val tx = (w + tile - 1) / tile; val ty = (h + tile - 1) / tile
            val wt = FloatArray(tx * ty)
            var kept = 0
            for (j in 0 until ty) for (i in 0 until tx) {
                val x0 = i * tile; val y0 = j * tile
                val x1 = minOf(x0 + tile, w); val y1 = minOf(y0 + tile, h)
                val inside = x0 + ox >= 0 && y0 + oy >= 0 && x1 + ox <= w && y1 + oy <= h
                var d = 0f; var m = 0f; var n = 0
                if (inside) for (y in y0 / 2 until y1 / 2) for (x in x0 / 2 until x1 / 2) {
                    d += abs(refB[y * bw + x] - exB[(y + fy) * bw + (x + fx)]); m += refB[y * bw + x]; n++
                }
                val meanD = if (n > 0) d / n else Float.MAX_VALUE
                val meanL = if (n > 0) m / n else 0f
                // shot noise grows with the light (~sqrt), plus a floor; four photosites are binned
                val allowed = 3f * kotlin.math.sqrt(maxOf(meanL, 0f) * 2f) + 0.004f * range * 4f + 0.04f * meanL
                // soft: fully in below 70% of the allowance, out above it
                val v = if (!inside) 0f else ((allowed - meanD) / (allowed * 0.3f)).coerceIn(0f, 1f)
                wt[j * tx + i] = v
                if (v > 0.5f) kept++
            }
            val tiles = tx * ty
            // the subject moved through much of the frame: leave this frame out entirely
            if (kept < tiles * 0.85f) {
                Trace.i("raw merge: frame ${k + 2} left out (only %d of %d tiles agree: movement)".format(kept, tiles))
                continue
            }
            // a tile that disagrees takes its neighbours' doubt too (no lone merged tile beside a moving edge)
            val wm = FloatArray(tx * ty) { idx ->
                val i = idx % tx; val j = idx / tx
                var mn = wt[idx]
                for (dj in -1..1) for (di in -1..1) { val ii = i + di; val jj = j + dj
                    if (ii in 0 until tx && jj in 0 until ty) mn = minOf(mn, wt[jj * tx + ii] + 0.5f) }
                minOf(mn, wt[idx])
            }
            // blended photosite by photosite, the tile weights interpolated between tile centres:
            // no block edges where merged meets single
            for (y in 0 until h) {
                val gy = ((y + 0.5f) / tile - 0.5f).coerceIn(0f, (ty - 1).toFloat())
                val j0 = gy.toInt().coerceAtMost(ty - 1); val j1 = minOf(j0 + 1, ty - 1); val fyw = gy - j0
                val row = y * w
                val sy = y + oy
                for (x in 0 until w) {
                    val gx = ((x + 0.5f) / tile - 0.5f).coerceIn(0f, (tx - 1).toFloat())
                    val i0 = gx.toInt().coerceAtMost(tx - 1); val i1 = minOf(i0 + 1, tx - 1); val fxw = gx - i0
                    val a0 = wm[j0 * tx + i0] + (wm[j0 * tx + i1] - wm[j0 * tx + i0]) * fxw
                    val a1 = wm[j1 * tx + i0] + (wm[j1 * tx + i1] - wm[j1 * tx + i0]) * fxw
                    val wgt = a0 + (a1 - a0) * fyw
                    val r = ref[row + x].toInt() and 0xFFFF
                    val sx = x + ox
                    val e = if (wgt > 0f && sx in 0 until w && sy in 0 until h) ex[sy * w + sx].toInt() and 0xFFFF else r
                    sum[row + x] += (r + (e - r) * wgt + 0.5f).toInt()
                }
            }
            Trace.i("raw merge: frame ${k + 2} shifted %.2f,%.2f photosites, %d of %d tiles agree".format(2 * (fx + subX), 2 * (fy + subY), kept, tiles))
            // For the super-resolution merge: the frame's precise place against the first, as an
            // affine map (shift, a hand's slight turn, a rolling shutter's skew), fitted by Gauss-Newton
            // (Lucas-Kanade) over the lens's crop on the binned images, from the shift found above.
            val aff: FloatArray? = null       // fitted at development (RawSuperRes): not to hold up the shutter
            if (burst != null) {
                val f = burst.name + ".f${burstFrames.length()}.raw16"
                File(burst.parentFile, f).writeBytes(ByteBuffer.allocate(w * h * 2).order(ByteOrder.LITTLE_ENDIAN).also { b -> for (v in ex) b.putShort(v) }.array())
                burstFrames.put(JSONObject().put("file", f).put("dx", 2.0 * (fx + subX)).put("dy", 2.0 * (fy + subY))
                    .put("weights", JSONArray(wm.map { (it * 1000).toInt() / 1000.0 }))
                    .also { o -> aff?.let { o.put("aff", JSONArray(it.map { v -> v.toDouble() })) } })
            }
            used++
        }
        // Back to 16 bits: the sum as it is when it fits (levels scaled), else the mean.
        val keepSum = white * used <= 65535f
        val out = ByteBuffer.allocate(w * h * 2).order(ByteOrder.LITTLE_ENDIAN)
        for (v in sum) out.putShort((if (keepSum) v else (v + used / 2) / used).coerceAtMost(65535).toShort())
        bin.writeBytes(out.array())
        if (keepSum) {
            meta.put("black", JSONArray((0 until 4).map { blackArr.getDouble(it) * used }))
            meta.put("white", white.toDouble() * used)
        }
        meta.put("mergedFrames", used)
        if (burst != null && burstFrames.length() > 1) {
            val tx = (w + tile - 1) / tile; val ty = (h + tile - 1) / tile
            File(burst.path + ".burst.json").writeText(JSONObject().put("width", w).put("height", h).put("tile", tile)
                .put("tx", tx).put("ty", ty).put("frames", burstFrames)
                // a single frame's own levels (the negative's are scaled when the sum is kept)
                .put("black", JSONArray((0 until 4).map { blackArr.getDouble(it) })).put("white", white.toDouble()).toString())
        }
        json.writeText(meta.toString())
        Trace.i("raw merge: $used frames in ${System.currentTimeMillis() - t0} ms (${if (keepSum) "sum kept" else "mean"})")
        return used
    }

    /**
     * Gauss-Newton fit of an affine map taking the first frame's binned picture [a] onto [b]
     * (x' = L x + t), over the middle of the frame the lens's [crop] takes (a margin round it),
     * started at the shift ([sx], [sy] binned px). Returned in photosite coordinates as
     * L00, L01, L10, L11, t0, t1 (photosite centres at whole numbers): frame k's photosite for the
     * first frame's q is L q + t. Samples that disagree strongly (something moving) count less.
     */
    internal fun fitAffine(a: FloatArray, b: FloatArray, w: Int, h: Int, sx: Float, sy: Float, crop: Float): FloatArray? {
        // a light blur steadies the gradients
        fun blur(src: FloatArray): FloatArray {
            val t = FloatArray(w * h); val o = FloatArray(w * h)
            for (y in 0 until h) for (x in 0 until w) { val l = src[y * w + maxOf(x - 1, 0)]; val r = src[y * w + minOf(x + 1, w - 1)]; t[y * w + x] = 0.25f * l + 0.5f * src[y * w + x] + 0.25f * r }
            for (y in 0 until h) for (x in 0 until w) { val u = t[maxOf(y - 1, 0) * w + x]; val d = t[minOf(y + 1, h - 1) * w + x]; o[y * w + x] = 0.25f * u + 0.5f * t[y * w + x] + 0.25f * d }
            return o
        }
        val cw = (w / maxOf(crop, 1f) * 1.25f).coerceAtMost(w - 40f); val ch = (h / maxOf(crop, 1f) * 1.25f).coerceAtMost(h - 40f)
        val A = blur(a); val B = blur(b)
        val cx = w / 2f; val cy = h / 2f
        val x0 = (cx - cw / 2).toInt(); val x1 = (cx + cw / 2).toInt(); val y0 = (cy - ch / 2).toInt(); val y1 = (cy + ch / 2).toInt()
        val step = maxOf(1, kotlin.math.round(kotlin.math.sqrt((x1 - x0) * (y1 - y0) / 60_000.0)).toInt())
        // p: a, b, tx, c, d, ty about the centre: x' = (1+a) xc + b yc + tx + cx
        val p = doubleArrayOf(0.0, 0.0, sx.toDouble(), 0.0, 0.0, sy.toDouble())
        fun sample(img: FloatArray, x: Double, y: Double): Float {
            val xi = kotlin.math.floor(x).toInt(); val yi = kotlin.math.floor(y).toInt()
            if (xi < 1 || yi < 1 || xi >= w - 2 || yi >= h - 2) return Float.NaN
            val fx = (x - xi).toFloat(); val fy = (y - yi).toFloat()
            val i = yi * w + xi
            val top = img[i] + (img[i + 1] - img[i]) * fx; val bot = img[i + w] + (img[i + w + 1] - img[i + w]) * fx
            return top + (bot - top) * fy
        }
        var scale = 1.0
        for (iter in 0 until 20) {
            val H = DoubleArray(36); val g = DoubleArray(6); var n = 0; var errSum = 0.0
            val errs = ArrayList<Float>()
            var y = y0
            while (y < y1) {
                var x = x0
                while (x < x1) {
                    val xc = x - cx; val yc = y - cy
                    val wx = (1 + p[0]) * xc + p[1] * yc + p[2] + cx; val wy = p[3] * xc + (1 + p[4]) * yc + p[5] + cy
                    val iv = sample(B, wx, wy)
                    if (!iv.isNaN()) {
                        val gx = (sample(B, wx + 1, wy) - sample(B, wx - 1, wy)) * 0.5f
                        val gy = (sample(B, wx, wy + 1) - sample(B, wx, wy - 1)) * 0.5f
                        if (!gx.isNaN() && !gy.isNaN()) {
                            val e = (iv - A[y * w + x]).toDouble()
                            // Huber: big disagreements (motion) pulled in
                            val r = kotlin.math.abs(e) / scale
                            val wt = if (r <= 1.345) 1.0 else 1.345 / r
                            val j = doubleArrayOf((gx * xc).toDouble(), (gx * yc).toDouble(), gx.toDouble(), (gy * xc).toDouble(), (gy * yc).toDouble(), gy.toDouble())
                            for (u in 0 until 6) { g[u] += wt * j[u] * e; for (v in u until 6) H[u * 6 + v] += wt * j[u] * j[v] }
                            n++; errSum += e * e; if (errs.size < 4000 && (n and 15) == 0) errs.add(kotlin.math.abs(e).toFloat())
                        }
                    }
                    x += step
                }
                y += step
            }
            if (n < 1000) { app.relens.Trace.i("super-res fit: too little overlap"); return null }
            for (u in 0 until 6) for (v in 0 until u) H[u * 6 + v] = H[v * 6 + u]
            // the first few steps move only the shift (a big hand movement first), then all six
            val d = if (iter < 4) {
                val a2 = H[2 * 6 + 2]; val b2 = H[2 * 6 + 5]; val c2 = H[5 * 6 + 5]; val det = a2 * c2 - b2 * b2
                if (kotlin.math.abs(det) < 1e-12) return null
                doubleArrayOf(0.0, 0.0, (c2 * g[2] - b2 * g[5]) / det, 0.0, 0.0, (a2 * g[5] - b2 * g[2]) / det)
            } else solve6(H, g) ?: return null
            for (u in 0 until 6) p[u] -= d[u]
            errs.sort(); if (errs.isNotEmpty()) scale = maxOf(errs[errs.size / 2] * 1.4826, 1e-3)
            if (iter >= 4 && kotlin.math.abs(d[2]) < 0.002 && kotlin.math.abs(d[5]) < 0.002 && kotlin.math.abs(d[0]) < 1e-6 && kotlin.math.abs(d[4]) < 1e-6) break
        }
        if (kotlin.math.abs(p[2] - sx) > 8 || kotlin.math.abs(p[5] - sy) > 8 || kotlin.math.abs(p[0]) > 0.03 || kotlin.math.abs(p[1]) > 0.03 ||
            kotlin.math.abs(p[3]) > 0.03 || kotlin.math.abs(p[4]) > 0.03) { app.relens.Trace.i("super-res fit off its start (%.2f,%.2f vs %.2f,%.2f; %.4f %.4f): not used".format(p[2], p[5], sx, sy, p[0], p[1])); return null }
        // binned centred -> photosites: binned centre xb = (xs - 0.5) / 2; xs' = 2 xb' + 0.5
        val l00 = 1 + p[0]; val l01 = p[1]; val l10 = p[3]; val l11 = 1 + p[4]
        val ox = 0.5 + 2 * cx; val oy = 0.5 + 2 * cy           // photosite coords of the binned centre, as xs = 2(xb) + 0.5 with xb = cx
        val t0 = 2 * p[2] + ox - (l00 * ox + l01 * oy); val t1 = 2 * p[5] + oy - (l10 * ox + l11 * oy)
        return floatArrayOf(l00.toFloat(), l01.toFloat(), l10.toFloat(), l11.toFloat(), t0.toFloat(), t1.toFloat())
    }

    private fun solve6(Hm: DoubleArray, g: DoubleArray): DoubleArray? {
        val a = Array(6) { r -> DoubleArray(7) { c -> if (c < 6) Hm[r * 6 + c] else g[r] } }
        for (c in 0 until 6) {
            var piv = c; for (r in c + 1 until 6) if (kotlin.math.abs(a[r][c]) > kotlin.math.abs(a[piv][c])) piv = r
            if (kotlin.math.abs(a[piv][c]) < 1e-12) return null
            val t = a[c]; a[c] = a[piv]; a[piv] = t
            for (r in 0 until 6) if (r != c) { val f = a[r][c] / a[c][c]; for (k in c until 7) a[r][k] -= f * a[c][k] }
        }
        return DoubleArray(6) { a[it][6] / a[it][it] }
    }
}
