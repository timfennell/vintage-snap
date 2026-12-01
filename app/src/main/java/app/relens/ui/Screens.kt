package app.relens.ui

import androidx.compose.foundation.gestures.detectTransformGestures

import androidx.compose.ui.graphics.graphicsLayer

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.Spacer
import androidx.compose.runtime.collectAsState
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.relens.film.filmStocks
import app.relens.optics.Movement
import app.relens.optics.fits
import app.relens.optics.lensBag
import app.relens.optics.lensFilters
import app.relens.optics.lensCollections
import kotlin.math.pow

@Composable
private fun Panel(title: String, subtitle: String, onBack: () -> Unit, content: @Composable ColumnScope.() -> Unit) {
    BackHandler(onBack = onBack)
    Column(Modifier.fillMaxSize().background(Palette.leather).statusBarsPadding().navigationBarsPadding().padding(12.dp)) {
        Row(Modifier.clip(RoundedCornerShape(8.dp)).clickable(onClick = onBack).heightIn(min = 56.dp).padding(end = 14.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Text("‹", color = Palette.amber, fontSize = 32.sp, modifier = Modifier.padding(start = 2.dp, end = 12.dp))
            Text(title, color = Palette.amber, fontSize = 18.sp, fontWeight = FontWeight.Bold, letterSpacing = 2.sp)
        }
        Text(subtitle, color = Palette.dim, fontSize = 11.sp, modifier = Modifier.padding(start = 26.dp, bottom = 8.dp))
        content()
    }
}

/** The camera bag: Vintage Click's shelves; tap a lens to mount it. */
@Composable
fun LensBagScreen(body: Body, haptics: Haptics, onBack: () -> Unit, startShelf: String? = null) {
    val mounted = body.lens
    var shelf by remember { mutableIntStateOf((lensCollections.map { it.name } + "Filters" + "Film" + "Focus").indexOf(startShelf).takeIf { it >= 0 }
        ?: lensCollections.indexOfFirst { it.name == mounted.collection }.coerceAtLeast(0)) }
    val filtersShelf = lensCollections.size
    val filmShelf = lensCollections.size + 1
    val focusShelf = lensCollections.size + 2
    Panel("CAMERA BAG", when (shelf) {
        filtersShelf -> "screw-in and drop-in filters: colour for b&w and colour film, ND, effects"
        filmShelf -> "film: loading a roll rewinds the one in the camera (frame ${body.framesShot} of ${body.stock.exposures})"
        focusShelf -> "focus calibration: each of the phone's cameras, once, against a tape measure"
        else -> lensCollections[shelf].about }, onBack) {
        // the shelves' tabs, scrolled so the open one shows (Filters and Film sit at the end)
        val tabs = rememberScrollState()
        androidx.compose.runtime.LaunchedEffect(tabs.maxValue) { if (shelf >= filtersShelf) tabs.scrollTo(tabs.maxValue) }
        Row(Modifier.horizontalScroll(tabs).padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            (lensCollections.map { it.name } + "Filters" + "Film" + "Focus").forEachIndexed { i, name ->
                Text(name, color = if (i == shelf) Palette.leather else Palette.cream, fontSize = 12.sp,
                    modifier = Modifier.clip(RoundedCornerShape(4.dp)).background(if (i == shelf) Palette.amber else Palette.panel)
                        .clickable { shelf = i; haptics.tick() }.padding(horizontal = 10.dp, vertical = 6.dp))
            }
        }
        if (shelf == filtersShelf) { FilterShelf(body, haptics, onBack); return@Panel }
        if (shelf == filmShelf) { FilmShelf(body, haptics, onBack); return@Panel }
        if (shelf == focusShelf) { FocusShelf(body, haptics, onBack); return@Panel }
        // Read the shelf here, not inside the lazy list's content lambda: that runs on a
        // snapshot change, and can see the Filters index before this recomposes away.
        val lenses = lensCollections.getOrNull(shelf)?.lenses.orEmpty().filter { body.rig.framingFor(it) != null }
        LazyColumn(Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp)).background(Palette.panel)) {
            // Only the lenses a phone camera can frame (not wider than the ultra-wide, not
            // so long the crop leaves under ~1 MP); each with what it leaves.
            itemsIndexed(lenses) { _, lens ->
                val on = lens.name == mounted.name
                Column(Modifier.fillMaxWidth().background(if (on) Color(0x33E8B04A) else Color.Transparent)
                    .clickable {
                        body.mount(lensBag.indexOfFirst { it.name == lens.name })
                        haptics.lensMounted()
                        onBack()
                    }.padding(horizontal = 12.dp, vertical = 10.dp)) {
                    // the name on its line, the specs on the next (a long note can't crush the name)
                    Text((if (on) "▶ " else "") + lens.name, color = if (on) Palette.amber else Palette.cream,
                        fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                    run {
                        val iris = if (lens.isPinhole) "pinhole ${lens.pinholeMM} mm" else if (lens.blades >= 3) "${lens.blades}-blade iris" else "round iris"
                        val move = when (val m = lens.movement) { is Movement.Tilt -> " · tilt ${m.maxDegrees.toInt()}°"; is Movement.Shift -> " · shift ${m.maxMM.toInt()} mm"; else -> "" }
                        val fr = body.rig.framingFor(lens)
                        val cam = fr?.cameraRole ?: "main"
                        // wider than any camera: shown at the widest view there is
                        val wider = fr != null && fr.camera.f36 > lens.focalMM * 1.005f
                        Text("$iris · close ${(lens.minFocusM * 100).toInt()} cm$move · $cam ${fr?.mpLabel ?: "-"}" +
                            if (wider) " · at the ultra-wide's %.0f mm view".format(fr!!.camera.f36) else "",
                            color = Palette.amber.copy(alpha = 0.75f), fontSize = 11.sp)
                    }
                    Text(lens.inspiredBy, color = Palette.dim, fontSize = 11.sp)
                }
            }
        }
    }
}

/** The filters: tap one to screw it on (a rear-filter lens takes colour and ND only). */
@Composable
private fun FilterShelf(body: Body, haptics: Haptics, onBack: () -> Unit) {
    val lens = body.lens
    LazyColumn(Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp)).background(Palette.panel)) {
        itemsIndexed(lensFilters) { i, f ->
            val on = i == body.filterIndex
            val fits = lens.fits(f)
            Row(Modifier.fillMaxWidth().background(if (on) Color(0x33E8B04A) else Color.Transparent)
                .clickable(enabled = fits) { body.screwOn(i); haptics.click(); onBack() }
                .padding(horizontal = 12.dp, vertical = 9.dp), verticalAlignment = Alignment.CenterVertically) {
                // a swatch of the filter's colour
                Box(Modifier.size(18.dp).clip(RoundedCornerShape(9.dp)).background(
                    Color(f.transmission[0].coerceIn(0f, 1f), f.transmission[1].coerceIn(0f, 1f), f.transmission[2].coerceIn(0f, 1f))))
                Spacer(Modifier.width(10.dp))
                Column(Modifier.weight(1f)) {
                    Text((if (on) "▶ " else "") + f.name, color = when { on -> Palette.amber; fits -> Palette.cream; else -> Palette.dim },
                        fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                    Text(if (fits) f.about else "doesn't fit the ${lens.name}: rear filters take colour and ND only",
                        color = Palette.dim, fontSize = 11.sp)
                }
                if (f.stops >= 0.25f) Text("-%.1f EV".format(f.stops), color = Palette.dim, fontSize = 11.sp)
            }
        }
    }
}

/** Loading film: the stock and how it will be rated (push / pull). Loading starts a fresh roll. */
@Composable
fun FilmScreen(body: Body, haptics: Haptics, onBack: () -> Unit) {
    Panel("LOAD FILM", "the roll in the camera (frame ${body.framesShot} of ${body.stock.exposures}) is rewound and put away", onBack) {
        FilmShelf(body, haptics, onBack)
    }
}

/** The film stocks, the rating (push / pull) and LOAD: on its own screen, and as the camera bag's Film shelf. */
@Composable
private fun ColumnScope.FilmShelf(body: Body, haptics: Haptics, onLoaded: () -> Unit) {
    var choice by remember { mutableIntStateOf(body.stockIndex) }
    var push by remember { mutableIntStateOf(body.push) }
    // your own prints, so each film can show one it made (the recent ones from the gallery)
    androidx.compose.runtime.LaunchedEffect(Unit) { body.refreshLightTable() }
        LazyColumn(Modifier.weight(1f).fillMaxWidth().clip(RoundedCornerShape(6.dp)).background(Palette.panel)) {
            itemsIndexed(filmStocks) { i, s ->
                val on = i == choice
                Row(Modifier.fillMaxWidth().background(if (on) Color(0x33E8B04A) else Color.Transparent)
                    .clickable { choice = i; haptics.tick() }.padding(horizontal = 12.dp, vertical = 9.dp)) {
                    Column(Modifier.weight(1f)) {
                        Text((if (on) "▶ " else "") + s.name, color = if (on) Palette.amber else Palette.cream, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                        Text(s.inspiredBy, color = Palette.dim, fontSize = 11.sp)
                    }
                    val kind = if (s.blackAndWhite) "B&W" else if (s.falseColourIR) "IR" else "colour"
                    Text("ISO ${s.iso.toInt()} · $kind · ${s.exposures} exp", color = Palette.dim, fontSize = 11.sp)
                }
            }
        }
        val iso = filmStocks[choice].iso
        // the chosen film, by example: the newest of your prints shot on it
        // the film at the rating chosen if you've shot it so (older prints don't record it), else at any
        val onFilm = body.darkroom.filter { it.stock == filmStocks[choice].name && it.preview != null }
        val atRating = onFilm.firstOrNull { it.push == push }
        val sampleEntry = atRating ?: onFilm.firstOrNull()
        val sample = sampleEntry?.preview
        var looking by remember { mutableStateOf(false) }
        Row(Modifier.fillMaxWidth().padding(top = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(width = 84.dp, height = 116.dp).clip(RoundedCornerShape(4.dp)).background(Color(0xFF15130F))
                .clickable(enabled = sample != null) { looking = true; haptics.tick() },
                contentAlignment = Alignment.Center) {
                if (sample != null) androidx.compose.foundation.Image(sample.asImageBitmap(), null,
                    contentScale = androidx.compose.ui.layout.ContentScale.Crop, modifier = Modifier.fillMaxSize())
                else Text("no prints on\nthis film yet", color = Palette.dim, fontSize = 10.sp, lineHeight = 12.sp,
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center)
            }
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(filmStocks[choice].name, color = Palette.amber, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                Text(filmStocks[choice].inspiredBy, color = Palette.dim, fontSize = 11.sp)
                val rated = sampleEntry?.push?.let { if (it == 0) "at box speed" else if (it > 0) "pushed +$it" else "pulled $it" }
                Text(when {
                    sample == null -> "shoot a roll to see it here"
                    atRating != null -> "your last frame on it, ${rated ?: ""} · tap to see its grain"
                    else -> "your last frame on it${rated?.let { ", $it" } ?: ""} (none yet at this rating) · tap to see its grain"
                }, color = Palette.dim, fontSize = 10.sp,
                    modifier = Modifier.padding(top = 4.dp))
            }
        }
        Row(Modifier.fillMaxWidth().padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.Center) {
            Text("◀", color = Palette.amber, fontSize = 22.sp, modifier = Modifier.clickable { if (push > -1) { push--; haptics.click() } }.padding(12.dp))
            Text("rate at EI ${(iso * 2f.pow(push)).toInt()}  " + when {
                push == 0 -> "(box speed)"; push > 0 -> "(push +$push)"; else -> "(pull $push)"
            }, color = Palette.amber, fontSize = 15.sp)
            Text("▶", color = Palette.amber, fontSize = 22.sp, modifier = Modifier.clickable { if (push < 3) { push++; haptics.click() } }.padding(12.dp))
        }
        Box(Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp)).background(Palette.amber)
            .clickable { body.loadRoll(choice, push); body.filmGoingIn(haptics.filmLoaded()); onLoaded() }.padding(14.dp), contentAlignment = Alignment.Center) {
            Text("LOAD ${filmStocks[choice].name.uppercase()}", color = Palette.leather, fontWeight = FontWeight.Bold)
        }
    if (looking && sampleEntry != null) FilmLoupe(sampleEntry) { looking = false }
}

/** The darkroom: prints as they come out. Hold a print to see the camera's own picture. */
@Composable
fun DarkroomScreen(body: Body, onBack: () -> Unit, openBench: () -> Unit) {
    Panel("DARKROOM", "prints are saved to Pictures/Vintage Snap", onBack) {
        // The print in high dynamic range as a linear DNG beside it.
        Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp)).background(Palette.panel).clickable { body.toggleDng() }
            .padding(horizontal = 12.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text("DNG BESIDE EACH PRINT", color = Palette.cream, fontSize = 12.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.sp)
                Text("the print in high dynamic range (film, grain and all), for a raw editor", color = Palette.dim, fontSize = 10.sp)
            }
            Text(if (body.dngOut) "ON" else "OFF", color = if (body.dngOut) Color(0xFF73F2B3) else Palette.dim, fontSize = 13.sp, fontWeight = FontWeight.Bold)
        }
        Spacer(Modifier.height(6.dp))
        Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp)).background(Palette.panel).clickable { body.toggleRaw() }
            .padding(horizontal = 12.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text("KEEP THE CAMERA RAW", color = Palette.cream, fontSize = 12.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.sp)
                Text("the phone's own untouched RAW, saved to the gallery beside the print", color = Palette.dim, fontSize = 10.sp)
            }
            Text(if (body.rawOut) "ON" else "OFF", color = if (body.rawOut) Color(0xFF73F2B3) else Palette.dim, fontSize = 13.sp, fontWeight = FontWeight.Bold)
        }
        Spacer(Modifier.height(10.dp))
        if (body.darkroom.isEmpty()) {
            Text("Nothing developed yet.", color = Palette.dim, modifier = Modifier.padding(12.dp))
        }
        LazyColumn(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            itemsIndexed(body.darkroom) { _, e ->
                Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp)).background(Palette.panel).padding(8.dp)) {
                    val bmp = e.thumb(Thumbs.MEDIUM)
                    if (bmp != null) {
                        Image(bmp.asImageBitmap(), null, contentScale = ContentScale.Fit,
                            modifier = Modifier.fillMaxWidth().aspectRatio(bmp.width / bmp.height.toFloat()))
                    } else {
                        Box(Modifier.fillMaxWidth().height(120.dp), contentAlignment = Alignment.Center) {
                            Text(e.status, color = Palette.dim, fontSize = 12.sp)
                        }
                    }
                    Text(e.label, color = Palette.cream, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp))
                    if (e.done) Text(e.status, color = Palette.dim, fontSize = 10.sp)
                }
            }
        }
        Spacer(Modifier.height(8.dp))
        Text("performance bench ›", color = Palette.dim, fontSize = 11.sp,
            modifier = Modifier.align(Alignment.End).clickable(onClick = openBench).padding(6.dp))
        Spacer(Modifier.width(1.dp))
    }
}


/**
 * The camera bag's Focus shelf: each of the phone's cameras, how far its focus readings can be
 * trusted, and CALIBRATE (or REDO): three steps on the camera screen, infinity measured by
 * itself and two targets at distances measured with a tape.
 */
@Composable
private fun FocusShelf(body: Body, haptics: Haptics, onBack: () -> Unit) {
    val cams = remember(body.focusLearnTick) { body.calibCameras() }
    val upState by body.models.upresState.collectAsState()
    LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        item {
            // ML upres: after the burst is stacked, a neural enlarger (Real-ESRGAN) makes the print
            // 2x or 4x the camera's crop, before the lens and the film are put on it
            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp)).background(Palette.panel).padding(12.dp)) {
                Text("ML UPRES", color = Palette.cream, fontSize = 13.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.sp)
                Text("After the burst is stacked, a neural enlarger makes the print 2x or 4x the camera's crop (up to 6144 px), before the lens and film go on. Slower to develop.",
                    color = Palette.dim, fontSize = 11.sp, modifier = Modifier.padding(vertical = 4.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    for ((f, label) in listOf(0 to "OFF", 2 to "2×", 4 to "4×")) {
                        val on = body.mlUpres == f
                        Text(label, color = if (on) Palette.leather else Palette.cream, fontSize = 13.sp, fontWeight = FontWeight.Bold,
                            modifier = Modifier.clip(RoundedCornerShape(4.dp)).background(if (on) Palette.amber else Palette.leather)
                                .clickable { body.setUpres(f); haptics.click() }.padding(horizontal = 16.dp, vertical = 8.dp))
                    }
                    Spacer(Modifier.width(4.dp))
                    val st = upState
                    Text(when {
                        body.mlUpres == 0 -> ""
                        st is app.relens.engine.Models.State.Downloading -> "fetching the model… %d%%".format((100 * st.done / maxOf(st.total, 1)).toInt())
                        st is app.relens.engine.Models.State.Failed -> "download failed: tap again"
                        st is app.relens.engine.Models.State.Ready -> "model ready"
                        else -> ""
                    }, color = if (st is app.relens.engine.Models.State.Failed) Palette.led else Palette.amber, fontSize = 11.sp)
                }
            }
        }
        item {
            Text("The phone reports where its lens is focused only roughly. Calibrate each camera once (a tape measure and two things to aim at); redo it if the distance readout ever disagrees with the tape.",
                color = Palette.dim, fontSize = 12.sp, modifier = Modifier.padding(bottom = 4.dp))
        }
        items(cams.size) { i ->
            val c = cams[i]
            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp)).background(Palette.panel).padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("${c.role.uppercase()} CAMERA", color = Palette.cream, fontSize = 13.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.sp)
                    Text("%.0f mm equivalent · camera %s".format(c.camera.f36, c.camera.id), color = Palette.dim, fontSize = 10.sp)
                    Text(c.status, color = if (c.done) Color(0xFF73F2B3) else Palette.amber, fontSize = 11.sp)
                }
                if (c.camera.focusCalibration != 2) Text(if (c.done) "REDO" else "CALIBRATE", color = Palette.leather, fontSize = 12.sp, fontWeight = FontWeight.Bold,
                    modifier = Modifier.clip(RoundedCornerShape(4.dp)).background(Palette.amber)
                        .clickable { body.startCalibration(c); haptics.click(); onBack() }.padding(horizontal = 12.dp, vertical = 8.dp))
            }
        }
        item { Credits() }
    }
}

/** What the app is made with, and the licences: each line opens its project. */
private val credits = listOf(
    Triple("Vintage Click", "GPL-3.0 · the lenses, film stocks, filters, sounds, lens and film shaders, and the icon", "https://github.com/timfennell/vintage-click"),
    Triple("Depth Anything V2 Small", "Apache-2.0 · relative depth for every print and the live finder", "https://github.com/DepthAnything/Depth-Anything-V2"),
    Triple("Metric3D v2 ViT-S", "BSD-2-Clause · the depth's scale in metres", "https://github.com/YvanYin/Metric3D"),
    Triple("Real-ESRGAN", "BSD-3-Clause · realesr-general-x4v3, the ML upres enlarger", "https://github.com/xinntao/Real-ESRGAN"),
    Triple("ONNX Runtime", "MIT · runs the models on the phone", "https://github.com/microsoft/onnxruntime"),
    Triple("ARCore", "Google APIs Terms of Service · parallax capture's depth", "https://developers.google.com/ar"),
    Triple("Jost", "SIL Open Font License · by indestructible type*, in place of Futura", "https://github.com/indestructible-type/Jost"),
)

@Composable
private fun Credits() {
    val uri = androidx.compose.ui.platform.LocalUriHandler.current
    val ctx = androidx.compose.ui.platform.LocalContext.current
    val version = remember { runCatching { ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName }.getOrNull() ?: "" }
    Column(Modifier.fillMaxWidth().padding(top = 12.dp).clip(RoundedCornerShape(6.dp)).background(Palette.panel).padding(12.dp)) {
        Text("CREDITS", color = Palette.cream, fontSize = 13.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.sp)
        Text("Vintage Snap $version · an Ohi Kor S3 · free software under GPL-3.0. Lens, film and camera makers' names are fictional.",
            color = Palette.dim, fontSize = 11.sp, modifier = Modifier.padding(top = 4.dp, bottom = 6.dp))
        Text("Relensed images are computational photographs and may be flagged by AI detectors", color = Palette.cream, fontSize = 11.sp, modifier = Modifier.padding(bottom = 6.dp))
        for ((name, what, url) in credits) {
            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(4.dp)).clickable { runCatching { uri.openUri(url) } }.padding(vertical = 6.dp)) {
                Text(name, color = Palette.amber, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                Text(what, color = Palette.dim, fontSize = 11.sp)
            }
        }
        Text("Source code: github.com/timfennell/vintage-snap", color = Palette.amber, fontSize = 11.sp,
            modifier = Modifier.padding(top = 6.dp).clip(RoundedCornerShape(4.dp))
                .clickable { runCatching { uri.openUri("https://github.com/timfennell/vintage-snap") } }.padding(vertical = 6.dp))
    }
}


/**
 * A print held under the loupe to see the film's grain: full resolution, starting at 3x on the
 * middle, pinch to go closer or back, drag to look round, tap to put it down.
 */
@Composable
private fun FilmLoupe(e: DarkroomEntry, onClose: () -> Unit) {
    androidx.activity.compose.BackHandler(onBack = onClose)
    val ctx = androidx.compose.ui.platform.LocalContext.current
    var big by remember(e) { mutableStateOf<android.graphics.Bitmap?>(null) }
    androidx.compose.runtime.LaunchedEffect(e) {
        big = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { runCatching {
            val open: () -> java.io.InputStream? = e.uri?.let { u -> { ctx.contentResolver.openInputStream(u) } }
                ?: e.file?.takeIf { it.exists() }?.let { f -> { f.inputStream() } } ?: return@runCatching null
            open()?.use { android.graphics.BitmapFactory.decodeStream(it) }
        }.getOrNull() }
    }
    var scale by remember { mutableStateOf(3f) }
    var pan by remember { mutableStateOf(androidx.compose.ui.geometry.Offset.Zero) }
    androidx.compose.ui.window.Dialog(onDismissRequest = onClose,
        properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().background(Color.Black).loupe(scale)
            .pointerInput(Unit) { detectTapGestures(onTap = { onClose() }) }
            .pointerInput(Unit) {
                detectTransformGestures { _, p, z, _ ->
                    scale = (scale * z).coerceIn(1f, 8f); pan += p
                }
            }, contentAlignment = Alignment.Center) {
            val img = big ?: e.preview
            if (img != null) androidx.compose.foundation.Image(img.asImageBitmap(), null,
                contentScale = androidx.compose.ui.layout.ContentScale.Fit,
                modifier = Modifier.fillMaxSize().graphicsLayer { scaleX = scale; scaleY = scale; translationX = pan.x; translationY = pan.y })
            Text(if (big == null) "loading the full print…" else "pinch · drag · tap to put it down", color = Palette.dim, fontSize = 11.sp,
                modifier = Modifier.align(Alignment.BottomCenter).padding(24.dp))
        }
    }
}
