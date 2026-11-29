package app.relens.engine

import android.opengl.GLES30
import org.json.JSONObject
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteOrder
import java.nio.channels.FileChannel

/**
 * The print's picture merged at super-resolution from the RAW burst RawMerge kept
 * (<name>.burst.json and its frames): rawsr.comp gathers every frame's photosites onto the
 * print's own grid, each frame at its sub-photosite shift. For lenses that crop the camera a
 * lot, where one binned frame would leave the print a quarter of its pixels.
 */
object RawSuperRes {
    /**
     * [rect]: what to cover, upright uv of the camera's whole frame (origin, size); [outW] x [outH]:
     * the texture made. Returns an upright, scene-linear RGBA16F texture with mips, or null.
     */
    fun develop(gl: Gl, burstJson: File, meta: File, rect: FloatArray, outW: Int, outH: Int, crop: Float = 2f): RawPicture? {
        val b = JSONObject(burstJson.readText())
        val m = JSONObject(meta.readText())
        val w = b.getInt("width"); val h = b.getInt("height")
        val frames = b.getJSONArray("frames")
        val n = minOf(frames.length(), 8)
        if (n < 2) return null
        val dir = burstJson.parentFile
        val t0 = System.currentTimeMillis()
        // the frames, as layers of one integer texture
        val arr = IntArray(1).also { GLES30.glGenTextures(1, it, 0) }[0]
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D_ARRAY, arr)
        GLES30.glTexStorage3D(GLES30.GL_TEXTURE_2D_ARRAY, 1, GLES30.GL_R16UI, w, h, n)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D_ARRAY, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_NEAREST)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D_ARRAY, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_NEAREST)
        GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 2)
        val off = FloatArray(16)
        val tx = b.getInt("tx"); val ty = b.getInt("ty"); val tile = b.getInt("tile")
        val wts = FloatArray(tx * ty * n) { 1f }
        for (k in 0 until n) {
            val f = frames.getJSONObject(k)
            val file = File(dir, f.getString("file"))
            val buf = RandomAccessFile(file, "r").use { it.channel.map(FileChannel.MapMode.READ_ONLY, 0, it.length()) }.order(ByteOrder.LITTLE_ENDIAN)
            GLES30.glTexSubImage3D(GLES30.GL_TEXTURE_2D_ARRAY, 0, 0, 0, k, w, h, 1, GLES30.GL_RED_INTEGER, GLES30.GL_UNSIGNED_SHORT, buf)
            off[2 * k] = f.getDouble("dx").toFloat(); off[2 * k + 1] = f.getDouble("dy").toFloat()
            f.optJSONArray("weights")?.let { a -> for (i in 0 until minOf(a.length(), tx * ty)) wts[k * tx * ty + i] = a.getDouble(i).toFloat() }
        }
        gl.checkErr("burst upload")
        val wtex = IntArray(1).also { GLES30.glGenTextures(1, it, 0) }[0]
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D_ARRAY, wtex)
        GLES30.glTexStorage3D(GLES30.GL_TEXTURE_2D_ARRAY, 1, GLES30.GL_R16F, tx, ty, n)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D_ARRAY, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D_ARRAY, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D_ARRAY, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D_ARRAY, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 4)
        GLES30.glTexSubImage3D(GLES30.GL_TEXTURE_2D_ARRAY, 0, 0, 0, 0, tx, ty, n, GLES30.GL_RED, GLES30.GL_FLOAT, floatBuffer(wts))
        gl.checkErr("burst weights")
        // each frame's affine map onto the first (L, t): frame k's photosite for the first's q is L q + t,
        // fitted here (Lucas-Kanade on 2 x 2 binned copies, over the crop) from the shift the merge found
        val affL = FloatArray(32); val affT = FloatArray(16)
        val ta = System.currentTimeMillis()
        val blackL = (b.optJSONArray("black") ?: m.getJSONArray("black")).let { a -> (0 until 4).sumOf { a.getDouble(it) } / 4 }.toFloat()
        fun shorts(f: File): ShortArray {
            val bb = RandomAccessFile(f, "r").use { it.channel.map(FileChannel.MapMode.READ_ONLY, 0, it.length()) }.order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
            return ShortArray(w * h).also { bb.get(it) }
        }
        val refBin = app.relens.camera.RawMerge.binnedOf(shorts(File(dir, frames.getJSONObject(0).getString("file"))), w, h, blackL)
        for (k in 1 until n) {
            val f = frames.getJSONObject(k)
            if (f.has("aff")) continue
            val exBin = app.relens.camera.RawMerge.binnedOf(shorts(File(dir, f.getString("file"))), w, h, blackL)
            val fit = runCatching { app.relens.camera.RawMerge.fitAffine(refBin, exBin, w / 2, h / 2,
                f.getDouble("dx").toFloat() / 2f, f.getDouble("dy").toFloat() / 2f, crop) }.getOrNull()
            if (fit != null) f.put("aff", org.json.JSONArray(fit.map { it.toDouble() }))
        }
        app.relens.Trace.i("super-res alignment: ${System.currentTimeMillis() - ta} ms")
        for (k in 0 until n) {
            val a = frames.getJSONObject(k).optJSONArray("aff")
            if (a != null && a.length() == 6) {
                // GLSL mat2 is column-major
                affL[4 * k] = a.getDouble(0).toFloat(); affL[4 * k + 1] = a.getDouble(2).toFloat()
                affL[4 * k + 2] = a.getDouble(1).toFloat(); affL[4 * k + 3] = a.getDouble(3).toFloat()
                affT[2 * k] = a.getDouble(4).toFloat(); affT[2 * k + 1] = a.getDouble(5).toFloat()
            } else { affL[4 * k] = 1f; affL[4 * k + 3] = 1f; affT[2 * k] = off[2 * k]; affT[2 * k + 1] = off[2 * k + 1] }
        }

        val (shadingTex, hasShading) = RawDeveloper.shading(gl, m)
        val (neutral, fm) = RawDeveloper.colour(m)
        val levels = 6
        val out = gl.texture(outW, outH, GLES30.GL_RGBA16F, levels = levels)
        val p = gl.use("rawsr")
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0); GLES30.glBindTexture(GLES30.GL_TEXTURE_2D_ARRAY, arr)
        GLES30.glUniform1i(GLES30.glGetUniformLocation(p, "uFrames"), 0)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE1); GLES30.glBindTexture(GLES30.GL_TEXTURE_2D_ARRAY, wtex)
        GLES30.glUniform1i(GLES30.glGetUniformLocation(p, "uWeights"), 1)
        gl.sampler(p, "uShading", 2, shadingTex)
        GLES30.glUniformMatrix2fv(GLES30.glGetUniformLocation(p, "uAffL"), 8, false, affL, 0)
        GLES30.glUniform2fv(GLES30.glGetUniformLocation(p, "uAffT"), 8, affT, 0)
        gl.u1f(p, "uHasShading", if (hasShading) 1f else 0f)
        gl.u1i(p, "uN", n)
        GLES30.glUniform2fv(GLES30.glGetUniformLocation(p, "uOff"), 8, off, 0)
        gl.u2f(p, "uTileUv", 1f / (tile * tx), 1f / (tile * ty))
        gl.u4f(p, "uRect", rect[0], rect[1], rect[2], rect[3])
        // the single frames' own levels (the merged negative's may be scaled by its frame count)
        val frames0 = maxOf(1, m.optInt("mergedFrames", 1))
        val scaled = frames0 > 1 && m.getDouble("white") * 1.0 / frames0 * frames0 <= 65535.0   // (older bursts: assume the sum was kept)
        val bl = b.optJSONArray("black") ?: m.getJSONArray("black")
        val div = if (!b.has("white") && scaled) frames0.toDouble() else 1.0
        gl.u4f(p, "uBlack", (bl.getDouble(0) / div).toFloat(), (bl.getDouble(1) / div).toFloat(), (bl.getDouble(2) / div).toFloat(), (bl.getDouble(3) / div).toFloat())
        gl.u1f(p, "uWhite", (if (b.has("white")) b.getDouble("white") else m.getDouble("white") / div).toFloat())
        gl.u1i(p, "uCfa", m.optInt("cfa", 0))
        gl.u3f(p, "uNeutral", neutral[0], neutral[1], neutral[2])
        GLES30.glUniformMatrix3fv(GLES30.glGetUniformLocation(p, "uCamToXyz"), 1, true, fm, 0)
        gl.u1i(p, "uRotate", m.optInt("orientation", 90))
        gl.u2f(p, "uSigma", 0.45f, 0.72f)
        gl.image(0, out, GLES30.GL_RGBA16F)
        // in strips (each a short dispatch: the GPU isn't held long enough to be reset)
        val strip = 192
        var y = 0
        while (y < outH) {
            gl.u2i(p, "uOrigin", 0, y)
            gl.dispatch(outW, minOf(strip, outH - y))
            gl.finish()
            y += strip
        }
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, out)
        GLES30.glGenerateMipmap(GLES30.GL_TEXTURE_2D)
        GLES30.glDeleteTextures(2, intArrayOf(arr, wtex), 0)
        gl.deleteTextures(shadingTex)
        gl.checkErr("super-res")
        app.relens.Trace.i("super-res: $n frames (${(0 until n).joinToString { "%.2f,%.2f".format(affT[2 * it], affT[2 * it + 1]) }}) -> ${outW}x$outH in ${System.currentTimeMillis() - t0} ms")
        return RawPicture(out, outW, outH, levels)
    }
}
