package app.relens.camera

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.ImageFormat
import android.hardware.camera2.*
import android.hardware.camera2.params.OutputConfiguration
import android.hardware.camera2.params.SessionConfiguration
import android.media.ImageReader
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File

/**
 * A test from the Mac (--ez maxres true): can an app read a camera's full-resolution RAW (the
 * 50 MP readout, not the binned 12.5 MP)? Asks once with the maximum-resolution pixel mode and
 * once without, and writes what came back (size, timing, levels) to files/tests/maxres.txt,
 * and the first full-resolution frame's 16-bit samples to files/tests/maxres_<id>.raw16.
 */
object MaxResProbe {
    @SuppressLint("MissingPermission")
    suspend fun run(context: Context, ids: List<String> = listOf("0")): String {
        val cm = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val out = StringBuilder()
        val th = HandlerThread("maxres").apply { start() }; val h = Handler(th.looper)
        for (id in ids) {
            val c = cm.getCameraCharacteristics(id)
            val caps = c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES)?.toList() ?: emptyList()
            val uhr = CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_ULTRA_HIGH_RESOLUTION_SENSOR in caps
            val maxMap = if (Build.VERSION.SDK_INT >= 31) c.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP_MAXIMUM_RESOLUTION) else null
            val maxRaw = maxMap?.getOutputSizes(ImageFormat.RAW_SENSOR)?.toList()
            val stdRaw = c.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)?.getOutputSizes(ImageFormat.RAW_SENSOR)?.toList()
            out.append("camera $id: ultra-high-res capability $uhr; RAW sizes standard $stdRaw; max-res map ${maxMap != null}, its RAW $maxRaw\n")
            val tries = listOf(
                Triple("max-res pixel mode, 8192x6144", 8192 to 6144, true),
                Triple("default pixel mode, 8192x6144", 8192 to 6144, false),
            )
            for ((label, size, maxMode) in tries) {
                val r = runCatching { capture(cm, id, size.first, size.second, maxMode, h, File(context.getExternalFilesDir("tests"), "maxres_${id}.raw16").takeIf { maxMode }) }
                out.append("  $label: ${r.getOrElse { "failed: ${it.javaClass.simpleName}: ${it.message}" }}\n")
            }
        }
        th.quitSafely()
        File(context.getExternalFilesDir("tests"), "maxres.txt").writeText(out.toString())
        app.relens.Trace.i("maxres probe:\n$out")
        return out.toString()
    }

    @SuppressLint("MissingPermission")
    private suspend fun capture(cm: CameraManager, id: String, w: Int, h: Int, maxMode: Boolean, hd: Handler, save: File?): String {
        val t0 = System.currentTimeMillis()
        val opened = CompletableDeferred<CameraDevice>()
        cm.openCamera(id, object : CameraDevice.StateCallback() {
            override fun onOpened(d: CameraDevice) { opened.complete(d) }
            override fun onDisconnected(d: CameraDevice) { d.close(); opened.completeExceptionally(IllegalStateException("disconnected")) }
            override fun onError(d: CameraDevice, e: Int) { d.close(); opened.completeExceptionally(IllegalStateException("open error $e")) }
        }, hd)
        val dev = withTimeoutOrNull(5000) { opened.await() } ?: error("open timed out")
        val reader = ImageReader.newInstance(w, h, ImageFormat.RAW_SENSOR, 2)
        try {
            val oc = OutputConfiguration(reader.surface)
            if (maxMode && Build.VERSION.SDK_INT >= 31) oc.addSensorPixelModeUsed(CameraMetadata.SENSOR_PIXEL_MODE_MAXIMUM_RESOLUTION)
            val configured = CompletableDeferred<CameraCaptureSession>()
            dev.createCaptureSession(SessionConfiguration(SessionConfiguration.SESSION_REGULAR, listOf(oc), { hd.post(it) },
                object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(s: CameraCaptureSession) { configured.complete(s) }
                    override fun onConfigureFailed(s: CameraCaptureSession) { configured.completeExceptionally(IllegalStateException("configure failed")) }
                }))
            val ses = withTimeoutOrNull(5000) { configured.await() } ?: error("configure timed out")
            val got = CompletableDeferred<String>()
            reader.setOnImageAvailableListener({ rd ->
                val img = rd.acquireLatestImage() ?: return@setOnImageAvailableListener
                val p = img.planes[0]; val buf = p.buffer
                var sum = 0L; var n = 0; var mx = 0
                val rowStride = p.rowStride
                var y = 0
                while (y < img.height) { var x = 0; while (x < img.width) { val v = buf.getShort(y * rowStride + x * 2).toInt() and 0xFFFF; sum += v; n++; if (v > mx) mx = v; x += 16 }; y += 16 }
                save?.let { f -> buf.rewind(); f.outputStream().channel.use { it.write(buf) } }
                got.complete("got ${img.width}x${img.height} RAW (row stride $rowStride), mean %.0f, max $mx, %d ms".format(sum.toDouble() / n, System.currentTimeMillis() - t0))
                img.close()
            }, hd)
            val req = dev.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
                addTarget(reader.surface)
                if (maxMode && Build.VERSION.SDK_INT >= 31) set(CaptureRequest.SENSOR_PIXEL_MODE, CameraMetadata.SENSOR_PIXEL_MODE_MAXIMUM_RESOLUTION)
            }.build()
            var fail: String? = null
            // a few frames for exposure to settle, the last one read
            repeat(3) { ses.capture(req, object : CameraCaptureSession.CaptureCallback() {
                override fun onCaptureFailed(s: CameraCaptureSession, r: CaptureRequest, f: CaptureFailure) { fail = "capture failed, reason ${f.reason}" }
            }, hd) }
            val res = withTimeoutOrNull(8000) { got.await() }
            ses.close()
            return res ?: (fail ?: "no image in 8 s")
        } finally { reader.close(); dev.close() }
    }
}
