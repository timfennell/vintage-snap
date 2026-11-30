package app.relens.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.util.LruCache
import androidx.compose.runtime.mutableIntStateOf
import app.relens.Trace
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import java.io.File

/**
 * The light table's thumbnails, kept by the app so the prints are never decoded again from the
 * gallery once they've been seen: small JPEGs in files/thumbs, one per print and level of detail,
 * named by the print's MediaStore id.
 *
 * Levels of detail, picked by how big a frame is on the screen:
 *  - [SMALL]  (384 px long side): the table at its usual zoom, the bench, the camera's corner
 *  - [MEDIUM] (1024 px): the loupe
 *  - [LARGE]  (2048 px): the loupe at its strongest, a frame or two on screen
 *
 * Only what's asked for is loaded, off the main thread, newest request first (so the frames on
 * screen come before the ones panned past); in memory an LRU by bytes holds them. A request that
 * is no longer wanted (scrolled off before its turn) is dropped. [version] ticks as they arrive,
 * so whatever drew a missing one draws again.
 */
object Thumbs {
    const val SMALL = 0
    const val MEDIUM = 1
    const val LARGE = 2
    private val sizes = intArrayOf(384, 1024, 2048)

    /** Ticks when thumbnails arrive: read it to be drawn again then. */
    val version = mutableIntStateOf(0)

    private var dir: File? = null
    private var context: Context? = null
    private val maxMem = Runtime.getRuntime().maxMemory()
    private fun lru(bytes: Long) = object : LruCache<Long, Bitmap>(bytes.coerceAtMost(Int.MAX_VALUE.toLong()).toInt()) {
        override fun sizeOf(key: Long, value: Bitmap) = value.allocationByteCount
    }
    private val small = lru(maxMem / 10)
    private val big = lru(maxMem / 7)                 // medium and large share it (keys apart by level)
    private fun cache(level: Int) = if (level == SMALL) small else big
    private fun key(id: Long, level: Int) = id * 4 + level

    private val lock = Object()
    private val queue = ArrayDeque<Long>()          // keys, newest last
    private val wanted = HashMap<Long, Long>()      // key -> when last asked for
    private val failed = HashSet<Long>()
    private var workers = 0
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val main = android.os.Handler(android.os.Looper.getMainLooper())
    @Volatile private var tickPosted = false

    fun init(ctx: Context) {
        if (dir != null) return
        context = ctx.applicationContext
        dir = File(ctx.filesDir, "thumbs").also { it.mkdirs() }
    }

    fun idOf(uri: Uri?): Long? = uri?.lastPathSegment?.toLongOrNull()
    private fun file(id: Long, level: Int) = File(dir, "${id}_$level.jpg")

    /** The level a frame [px] tall on the screen wants. */
    fun levelFor(px: Float) = when {
        px <= sizes[SMALL] * 1.15f -> SMALL
        px <= sizes[MEDIUM] * 1.15f -> MEDIUM
        else -> LARGE
    }

    /**
     * The best thumbnail at hand for the print [uri] at [level]: that level if it's loaded, else
     * the nearest other one loaded (lower first), else null. Asks for [level] if it isn't loaded.
     */
    fun get(uri: Uri?, level: Int): Bitmap? {
        val id = idOf(uri) ?: return null
        version.intValue                       // drawn again when thumbnails arrive
        cache(level).get(key(id, level))?.let { return it }
        request(id, level, uri!!)
        for (l in level - 1 downTo SMALL) cache(l).get(key(id, l))?.let { return it }
        for (l in level + 1..LARGE) cache(l).get(key(id, l))?.let { return it }
        return null
    }

    /** A print just developed: its thumbnails made now from the [preview] in hand. */
    fun seed(uri: Uri?, preview: Bitmap) {
        val id = idOf(uri) ?: return
        scope.launch {
            runCatching {
                for (level in SMALL..MEDIUM) {
                    val b = fit(preview, sizes[level])
                    write(id, level, b)
                    cache(level).put(key(id, level), b)
                }
                tick()
            }.onFailure { Trace.w("thumbnail not seeded", it) }
        }
    }

    /** A print gone from the gallery: its thumbnails go too. */
    fun forget(id: Long) {
        for (level in SMALL..LARGE) { cache(level).remove(key(id, level)); file(id, level).delete() }
        synchronized(lock) { for (level in SMALL..LARGE) { wanted.remove(key(id, level)); failed.remove(key(id, level)) } }
    }

    /** Thumbnail files of prints no longer in the gallery ([keep]: the ids that are). */
    fun prune(keep: Set<Long>) {
        val files = dir?.listFiles() ?: return
        var n = 0
        for (f in files) {
            val id = f.name.substringBefore('_').toLongOrNull() ?: continue
            if (id !in keep) { forget(id); n++ }
        }
        if (n > 0) Trace.i("thumbnails: $n files of deleted prints released")
    }

    private fun request(id: Long, level: Int, uri: Uri) {
        val k = key(id, level)
        synchronized(lock) {
            if (k in failed) return
            val fresh = k !in wanted
            wanted[k] = System.currentTimeMillis()
            if (fresh) queue.addLast(k) else { queue.remove(k); queue.addLast(k) }  // asked again: to the front
            uris[id] = uri
            if (workers < 2) { workers++; scope.launch { work() } }
        }
    }
    private val uris = HashMap<Long, Uri>()

    private fun work() {
        while (true) {
            var k = -1L; var uri: Uri? = null
            synchronized(lock) {
                // the newest request first; ones not asked for again lately are dropped
                val now = System.currentTimeMillis()
                while (queue.isNotEmpty()) {
                    val c = queue.removeLast()
                    val u = uris[c / 4]
                    if (u != null && now - (wanted[c] ?: 0L) < 4000) { k = c; uri = u; break }
                    wanted.remove(c)
                }
                if (uri == null) workers--
            }
            if (uri == null) return
            val id = k / 4; val level = (k % 4).toInt()
            val bmp = runCatching { load(id, level, uri!!) }.onFailure { Trace.w("thumbnail $id/$level not made", it) }.getOrNull()
            if (bmp == null) Trace.w("thumbnail $id/$level: nothing decoded")
            synchronized(lock) { wanted.remove(k); if (bmp == null) failed += k }
            if (bmp != null) { cache(level).put(k, bmp); tick() }
        }
    }

    /** From its file if made before, else made now from the next level up or the print itself, and kept. */
    private fun load(id: Long, level: Int, uri: Uri): Bitmap? {
        val f = file(id, level)
        if (f.exists()) BitmapFactory.decodeFile(f.path)?.let { return it }
        // a bigger thumbnail already made shrinks faster than the print decodes
        for (l in level + 1..LARGE) {
            val up = cache(l).get(key(id, l)) ?: file(id, l).takeIf { it.exists() }?.let { BitmapFactory.decodeFile(it.path) } ?: continue
            return fit(up, sizes[level]).also { write(id, level, it) }
        }
        val cr = context?.contentResolver ?: return null
        val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        (cr.openInputStream(uri) ?: return null).use { BitmapFactory.decodeStream(it, null, o) }   // bounds only: returns null by design
        if (o.outWidth <= 0 || o.outHeight <= 0) return null
        var ss = 1; while (maxOf(o.outWidth, o.outHeight) / (ss * 2) >= sizes[level]) ss *= 2
        val raw = cr.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, BitmapFactory.Options().apply { inSampleSize = ss }) } ?: return null
        val b = fit(raw, sizes[level])
        if (b !== raw) raw.recycle()
        write(id, level, b)
        return b
    }

    private fun fit(b: Bitmap, long: Int): Bitmap {
        val s = long.toFloat() / maxOf(b.width, b.height)
        if (s >= 1f) return b
        return Bitmap.createScaledBitmap(b, maxOf(1, (b.width * s).toInt()), maxOf(1, (b.height * s).toInt()), true)
    }

    private fun write(id: Long, level: Int, b: Bitmap) {
        val f = file(id, level)
        val tmp = File(f.parentFile, f.name + ".part")
        runCatching {
            tmp.outputStream().use { b.compress(Bitmap.CompressFormat.JPEG, 90, it) }
            tmp.renameTo(f)
        }.onFailure { tmp.delete() }
    }

    /** One tick for a burst of arrivals (a redraw per ~1/30 s at most). */
    private fun tick() {
        if (tickPosted) return
        tickPosted = true
        main.postDelayed({ tickPosted = false; version.intValue++ }, 33)
    }
}
