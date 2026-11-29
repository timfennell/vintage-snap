package app.relens.ui

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.launch
import app.relens.spike.BenchActivity
import java.io.File

class MainActivity : ComponentActivity() {
    private val body: Body by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        app.relens.Trace.init(this)
        if (intent.getBooleanExtra("logical", false)) body.rig.useLogical = true
        // --ez nomerge true (testing): single RAW frames, no burst merge
        if (intent.getBooleanExtra("nomerge", false)) body.rig.burstMerge = false
        enableEdgeToEdge()
        // the volume keys turn the camera's sounds (the media volume)
        volumeControlStream = android.media.AudioManager.STREAM_MUSIC
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        // The app owns files/models (scripts/install.sh pushes the depth model there).
        File(getExternalFilesDir(null), "models").mkdirs()
        val haptics = Haptics(this)
        setContent {
            // The body's lettering: Jost, a free geometric face after Futura.
            // The body's lettering is part of the camera: large system font sizes are allowed a
            // little, not so much that readouts and rings spill out of their places.
            val d = androidx.compose.ui.platform.LocalDensity.current
            androidx.compose.runtime.CompositionLocalProvider(
                androidx.compose.ui.platform.LocalDensity provides androidx.compose.ui.unit.Density(d.density, minOf(d.fontScale, 1.15f))) {
                androidx.compose.foundation.layout.Box(androidx.compose.ui.Modifier.fillMaxSize().background(Palette.leather)) {
                    androidx.compose.material3.ProvideTextStyle(androidx.compose.ui.text.TextStyle(fontFamily = Futuraish)) { App(body, haptics) }
                }
            }
        }
        // Testing from the Mac: --es testshot "<lens name part>": a real shot into the test folder (no roll, no gallery).
        intent.getStringExtra("testshot")?.let { want ->
            window.decorView.postDelayed({
                app.relens.optics.lensBag.indexOfFirst { it.name.contains(want, ignoreCase = true) }.takeIf { it >= 0 }?.let { body.mount(it) }
                window.decorView.postDelayed({
                    lifecycleScope.launch {
                        val r = runCatching { body.rig.shoot(java.io.File(getExternalFilesDir("tests"), ""), "testshot") }
                        app.relens.Trace.i("test shot: ${r.getOrNull()?.let { "jpeg ${it.jpeg.length()} dng ${it.dng?.length()}" } ?: r.exceptionOrNull()?.message}")
                        val exp = r.getOrNull() ?: return@launch
                        exp.merging?.await()
                        body.rig.grabLightMap(java.io.File(getExternalFilesDir("tests"), ""), "testshot")
                        val fr = body.rig.framing.value ?: return@launch
                        val dev = runCatching { body.developer.develop(app.relens.engine.DevelopJob(exp.jpeg, exp.dng, body.focusX, body.focusY,
                            exp.cameraFocusD, body.lens, body.fNumber, body.focusM, body.stock, body.push, 0,
                            publish = false, filter = body.filter, crop = fr.crop,
                            focalOverLong = fr.camera.focalMM / fr.camera.sensorLongMM)) }
                        dev.getOrNull()?.file?.copyTo(java.io.File(getExternalFilesDir("tests"), "testprint.jpg"), overwrite = true)
                        app.relens.Trace.i("test print: ${dev.getOrNull()?.timings ?: dev.exceptionOrNull()?.message}")
                    }
                }, 3000)
            }, 3000)
        }
        // Testing from the Mac: --ez maxres true: can the full 50 MP RAW be read? (files/tests/maxres.txt)
        if (intent.getBooleanExtra("maxres", false)) window.decorView.postDelayed({
            lifecycleScope.launch { body.rig.pause(); kotlinx.coroutines.delay(800)
                runCatching { app.relens.camera.MaxResProbe.run(this@MainActivity, (intent.getStringExtra("ids") ?: "0").split(",")) }
                    .onFailure { android.util.Log.e("Relens", "maxres probe failed", it) } }
        }, 2500)
        // Testing from the Mac: re-develop a negative with given settings into the test folder.
        //   --es redevelop R016_F07_225747 --es lens "Kor 35mm" --ef f 1.4 --ef focusm 0.3 --ef crop 1.43 --es stock "E-Chrome"
        intent.getStringExtra("redevelop")?.let { neg ->
            window.decorView.postDelayed({
                lifecycleScope.launch {
                    val dir = java.io.File(getExternalFilesDir("negatives"), "")
                    val lens = app.relens.optics.lensBag.first { it.name.contains(intent.getStringExtra("lens") ?: "Kor 50mm", ignoreCase = true) }
                    val stock = app.relens.film.filmStocks.first { it.name.contains(intent.getStringExtra("stock") ?: "Portrait 400", ignoreCase = true) }
                    val fm = intent.getFloatExtra("focusm", -1f).takeIf { it > 0 }
                    val job = app.relens.engine.DevelopJob(java.io.File(dir, "$neg.jpg"), java.io.File(dir, "$neg.dng").takeIf { it.exists() },
                        intent.getFloatExtra("fx", 0.5f), intent.getFloatExtra("fy", 0.5f), null, lens,
                        intent.getFloatExtra("f", lens.maxAperture), fm, stock, intent.getIntExtra("push", 0), 0, publish = false,
                        crop = intent.getFloatExtra("crop", 0f), focalOverLong = 5.56f / 8.19f, saveDng = intent.getBooleanExtra("dng", false), plate = !intent.getBooleanExtra("noplate", false), reciprocity = intent.getFloatExtra("recip", 0f),
                        upres = intent.getIntExtra("upres", 0), upresModel = body.models.upresFile)
                    // --ez dumpgather true: also the picture right after the gather (lens_<neg>.f16), for the iOS port.
                    body.developer.gatherDump = if (intent.getBooleanExtra("dumpgather", false))
                        java.io.File(getExternalFilesDir("tests"), "lens_$neg.f16") else null
                    val r = runCatching { body.developer.develop(job) }
                    body.developer.gatherDump = null
                    r.getOrNull()?.file?.copyTo(java.io.File(getExternalFilesDir("tests"), "redevelop_$neg.jpg"), overwrite = true)
                    android.util.Log.i("Relens", "redevelop $neg: ${r.getOrNull()?.timings ?: r.exceptionOrNull()?.message}")
                }
            }, 3000)
        }
        // Testing from the Mac: --es rawdev R001_F01_154320: that RAW negative developed alone
        // (no lens, no film) into files/tests/rawdev_<neg>.f16, to compare with the iOS port.
        intent.getStringExtra("rawdev")?.let { neg ->
            window.decorView.postDelayed({
                lifecycleScope.launch {
                    val dir = java.io.File(getExternalFilesDir("negatives"), "")
                    val r = runCatching { body.developer.rawDevelopTest(java.io.File(dir, "$neg.raw16"),
                        java.io.File(dir, "$neg.rawmeta.json"), java.io.File(getExternalFilesDir("tests"), "rawdev_$neg.f16")) }
                    android.util.Log.i("Relens", "rawdev $neg: ${r.exceptionOrNull()?.message ?: "ok"}")
                }
            }, 3000)
        }
        // Testing from the Mac: --es depthtest R001_F01_154320: Depth Anything on that negative's
        // whole JPEG into files/tests/depth_<neg>.f32, to compare with the iOS port.
        intent.getStringExtra("depthtest")?.let { neg ->
            window.decorView.postDelayed({
                lifecycleScope.launch {
                    val r = runCatching { body.developer.depthTest(java.io.File(getExternalFilesDir("negatives"), "$neg.jpg"),
                        java.io.File(getExternalFilesDir("tests"), "depth_$neg.f32")) }
                    android.util.Log.i("Relens", "depthtest $neg: ${r.exceptionOrNull()?.message ?: "ok"}")
                }
            }, 3000)
        }
        // --ef parallaxtest <subject m>: the parallax guide on its own, into files/tests/par.
        if (intent.hasExtra("parallaxtest")) window.decorView.postDelayed({
            body.parallaxTest(java.io.File(getExternalFilesDir("tests"), "par"), intent.getFloatExtra("parallaxtest", 1.5f))
        }, 4000)
        // --es mount "<lens>" [--ef tiltx d --ef tilty d]: mount a lens (and rock it) for a look at the finder
        intent.getStringExtra("mount")?.let { want ->
            window.decorView.postDelayed({
                app.relens.optics.lensBag.indexOfFirst { it.name.contains(want, ignoreCase = true) }.takeIf { it >= 0 }?.let { body.mount(it) }
                body.tiltX = intent.getFloatExtra("tiltx", 0f); body.tiltY = intent.getFloatExtra("tilty", 0f)
            }, 2500)
        }
        // --ez fetchmodels true (testing from the Mac): start the depth models' download
        if (intent.getBooleanExtra("fetchmodels", false)) body.downloadModels()
        // --ez lensreport true: what each lens gets on this phone, into the log
        if (intent.getBooleanExtra("lensreport", false)) app.relens.Trace.i("lens report:\n" + body.rig.lensReport(app.relens.optics.lensBag))
        // --ez livedepthbench true: time the free-size depth model at the live finder's size
        if (intent.getBooleanExtra("livedepthbench", false)) lifecycleScope.launch(kotlinx.coroutines.Dispatchers.Default) {
            val f = java.io.File(getExternalFilesDir(null), "models/da2s_fp32.onnx")
            for ((h, w) in listOf(140 to 182, 168 to 224, 196 to 266)) runCatching {
                app.relens.engine.DepthEstimator(f, Pair(h, w)).use { d ->
                    val b = android.graphics.Bitmap.createBitmap(w, h, android.graphics.Bitmap.Config.ARGB_8888)
                    d.estimate(b)
                    val t0 = System.nanoTime(); repeat(3) { d.estimate(b) }
                    app.relens.Trace.i("live depth bench %dx%d: %d ms".format(h, w, (System.nanoTime() - t0) / 3_000_000))
                }
            }.onFailure { app.relens.Trace.w("live depth bench $h x $w failed", it) }
        }
        if (intent.hasExtra("logicaltest")) window.decorView.postDelayed({ lifecycleScope.launch { body.rig.logicalTest() } }, 9000)
        // Testing from the Mac: --es rawtest "<lens name part>": a RAW-only capture to a test folder (no roll, no gallery).
        intent.getStringExtra("rawtest")?.let { want ->
            window.decorView.postDelayed({
                app.relens.optics.lensBag.indexOfFirst { it.name.contains(want, ignoreCase = true) }.takeIf { it >= 0 }?.let { body.mount(it) }
                window.decorView.postDelayed({
                    lifecycleScope.launch { body.rig.rawTest(java.io.File(getExternalFilesDir("tests"), "rawtest.dng")) }
                }, 3000)
            }, 3000)
        }
        // Testing from the Mac: adb shell am start -n app.vintagesnap/app.relens.ui.MainActivity --es autoshoot "<lens name part>"
        intent.getStringExtra("autoshoot")?.let { want ->
            window.decorView.postDelayed({
                app.relens.optics.lensBag.indexOfFirst { it.name.contains(want, ignoreCase = true) }.takeIf { it >= 0 }?.let { body.mount(it) }
                window.decorView.postDelayed({ body.shoot() }, 3000)
            }, 3000)
        }
    }

    @Composable
    private fun App(body: Body, haptics: Haptics) {
        var granted by remember {
            mutableStateOf(ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED)
        }
        val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted = it }
        LaunchedEffect(Unit) { if (!granted) ask.launch(Manifest.permission.CAMERA) }
        if (!granted) {
            Box(Modifier.fillMaxSize().background(Palette.leather).clickable { ask.launch(Manifest.permission.CAMERA) },
                contentAlignment = Alignment.Center) {
                Text("The camera needs permission to see.\nTap to ask again.", color = Palette.cream, fontSize = 16.sp,
                    modifier = Modifier.padding(24.dp))
            }
            return
        }
        // The picture follows how the phone is held; the body is drawn upright always.
        androidx.compose.runtime.DisposableEffect(Unit) {
            val l = object : android.view.OrientationEventListener(this@MainActivity) {
                override fun onOrientationChanged(deg: Int) {
                    if (deg == ORIENTATION_UNKNOWN) return
                    body.rig.deviceRotation = ((deg + 45) / 90 % 4) * 90
                }
            }
            l.enable()
            onDispose { l.disable() }
        }
        // --es screen darkroom (testing from the Mac): open on that screen
        var screen by rememberSaveable { mutableStateOf(intent.getStringExtra("screen") ?: "camera") }
        when (screen) {
            "bag" -> LensBagScreen(body, haptics, onBack = { screen = "camera" }, startShelf = intent.getStringExtra("shelf"))
            "film" -> FilmScreen(body, haptics) { screen = "camera" }
            "darkroom" -> LightTableScreen(body, initialScale = intent.getFloatExtra("tablezoom", 1f), onBack = { screen = "camera" },
                openBench = { startActivity(Intent(this, BenchActivity::class.java)) })
            else -> CameraScreen(body, haptics,
                openBag = { screen = "bag" }, openFilm = { screen = "film" }, openDarkroom = { screen = "darkroom" })
        }
    }
}
