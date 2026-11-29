package app.relens.engine

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.opengl.GLES30
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer

/**
 * ML upres after stacking: the print's source (the stacked or super-resolved RAW, or the JPEG)
 * at the camera's own detail, enlarged 4x by Real-ESRGAN's compact general model (in tiles,
 * through ONNX Runtime), then fitted to the print's size on the GPU. The model sees an 8-bit
 * picture: for a RAW source, what it clipped (the highlights over white) is taken back from the
 * RAW itself, so the print keeps its range. Grain, halation and the lens come after, as ever.
 */
object UpresML {
    private const val TILE = 192
    private const val PAD = 12
    private const val IN_MAX = 2304          // the model's input long side at most (its output is 4x)

    /** Returns an RGBA16F texture (with mips) of [outW] x [outH] in the source's own encoding. */
    fun run(g: Gl, model: File, src: Int, srcRect: FloatArray, linear: Boolean, exposure: Float,
            nativeW: Int, nativeH: Int, outW: Int, outH: Int): Int {
        val t0 = System.currentTimeMillis()
        // the model's input: the crop at the camera's own resolution (no larger than IN_MAX)
        val k = minOf(1f, IN_MAX / maxOf(nativeW, nativeH).toFloat())
        val iw = (nativeW * k).toInt(); val ih = (nativeH * k).toInt()
        val inTex = g.texture(iw, ih, GLES30.GL_RGBA8)
        run {
            val p = g.use("upres_in")
            g.sampler(p, "uSrc", 0, src)
            g.u4f(p, "uSrcRect", srcRect[0], srcRect[1], srcRect[2], srcRect[3])
            g.u1i(p, "uLinear", if (linear) 1 else 0)
            g.u1f(p, "uExposure", exposure)
            g.image(0, inTex, GLES30.GL_RGBA8)
            g.dispatch(iw, ih)
        }
        val inBuf = ByteBuffer.allocateDirect(iw * ih * 4).order(ByteOrder.nativeOrder())
        g.readRgba8(inTex, iw, ih, inBuf); g.deleteTextures(inTex)
        // the model, tile by tile (each with a margin it sees but doesn't keep)
        val ow = iw * 4; val oh = ih * 4
        val outBuf = ByteBuffer.allocateDirect(ow * oh * 4).order(ByteOrder.nativeOrder())
        val env = OrtEnvironment.getEnvironment()
        OrtSession.SessionOptions().use { o ->
            o.setIntraOpNumThreads(4)
            o.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            runCatching { o.addXnnpack(mapOf("intra_op_num_threads" to "4")) }
            env.createSession(model.absolutePath, o).use { ses ->
                val inName = ses.inputNames.first()
                var ty = 0
                while (ty < ih) {
                    var tx = 0
                    while (tx < iw) {
                        val x0 = maxOf(0, tx - PAD); val y0 = maxOf(0, ty - PAD)
                        val x1 = minOf(iw, tx + TILE + PAD); val y1 = minOf(ih, ty + TILE + PAD)
                        val tw = x1 - x0; val th = y1 - y0
                        val f = FloatBuffer.allocate(3 * tw * th)
                        val plane = tw * th
                        val arr = f.array()
                        for (y in 0 until th) for (x in 0 until tw) {
                            val i = ((y0 + y) * iw + (x0 + x)) * 4
                            val o2 = y * tw + x
                            arr[o2] = (inBuf.get(i).toInt() and 0xFF) / 255f
                            arr[plane + o2] = (inBuf.get(i + 1).toInt() and 0xFF) / 255f
                            arr[2 * plane + o2] = (inBuf.get(i + 2).toInt() and 0xFF) / 255f
                        }
                        OnnxTensor.createTensor(env, f, longArrayOf(1, 3, th.toLong(), tw.toLong())).use { t ->
                            ses.run(mapOf(inName to t)).use { r ->
                                val out = (r[0] as OnnxTensor).floatBuffer
                                val OW = tw * 4; val OP = OW * th * 4
                                // keep only the tile's own part (not its margin)
                                val kx0 = (tx - x0) * 4; val ky0 = (ty - y0) * 4
                                val kx1 = kx0 + minOf(TILE, iw - tx) * 4; val ky1 = ky0 + minOf(TILE, ih - ty) * 4
                                for (y in ky0 until ky1) {
                                    val dy = y0 * 4 + y
                                    for (x in kx0 until kx1) {
                                        val o3 = y * OW + x
                                        val d = (dy * ow + x0 * 4 + x) * 4
                                        outBuf.put(d, (out.get(o3).coerceIn(0f, 1f) * 255f + 0.5f).toInt().toByte())
                                        outBuf.put(d + 1, (out.get(OP + o3).coerceIn(0f, 1f) * 255f + 0.5f).toInt().toByte())
                                        outBuf.put(d + 2, (out.get(2 * OP + o3).coerceIn(0f, 1f) * 255f + 0.5f).toInt().toByte())
                                        outBuf.put(d + 3, 0xFF.toByte())
                                    }
                                }
                            }
                        }
                        tx += TILE
                    }
                    ty += TILE
                }
            }
        }
        val tModel = System.currentTimeMillis() - t0
        // to the print's size, and back to the source's encoding
        val levels = 1 + (31 - Integer.numberOfLeadingZeros(maxOf(ow, oh))).coerceAtMost(6)
        val mlTex = g.texture(ow, oh, GLES30.GL_RGBA8, levels = levels)
        outBuf.position(0)
        g.upload(mlTex, ow, oh, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, outBuf)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, mlTex); GLES30.glGenerateMipmap(GLES30.GL_TEXTURE_2D)
        val out = g.texture(outW, outH, GLES30.GL_RGBA16F, levels = 6)
        run {
            val p = g.use("upres_out")
            g.sampler(p, "uMl", 0, mlTex)
            g.sampler(p, "uSrc", 1, src)
            g.u4f(p, "uSrcRect", srcRect[0], srcRect[1], srcRect[2], srcRect[3])
            g.u1i(p, "uLinear", if (linear) 1 else 0)
            g.u1f(p, "uExposure", exposure)
            g.u1f(p, "uLod", maxOf(0f, (Math.log((ow / outW.toFloat()).toDouble()) / Math.log(2.0)).toFloat()))
            g.image(0, out, GLES30.GL_RGBA16F)
            g.dispatch(outW, outH)
        }
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, out); GLES30.glGenerateMipmap(GLES30.GL_TEXTURE_2D)
        g.deleteTextures(mlTex)
        g.checkErr("ML upres")
        app.relens.Trace.i("ML upres: ${iw}x$ih -> ${ow}x$oh (model ${tModel} ms) -> ${outW}x$outH, ${System.currentTimeMillis() - t0} ms")
        return out
    }
}
