package app.relens.engine

import android.graphics.Bitmap
import java.io.BufferedOutputStream
import java.io.File
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.roundToInt

/**
 * A linear DNG of the print in high dynamic range: three 16-bit samples a pixel (LinearRaw, so
 * no demosaic), in linear sRGB primaries with a D65 white, with the lens and the film in it
 * (linear.comp: the stock's colour, contrast, grain, halation) but not squeezed into a print's
 * range. Editable as a raw file (white balance, exposure, tone) in Lightroom, Camera Raw,
 * Snapseed, darktable and the like.
 *
 * Laid out as a camera's DNG is, for the readers that only know those (Snapseed among them):
 *  - IFD 0: a small RGB thumbnail, and the colour tags
 *  - its first SubIFD: the picture, 16-bit unsigned integers (floats are DNG 1.4 only, and
 *    many readers refuse them)
 *  - its second: the print as a JPEG preview, full size
 *
 * Highlights are kept up to [HEADROOM] stops over diffuse white: 1.0 is written at 65535 >> HEADROOM
 * and BaselineExposure brings it back up, so a converter opens it at the print's brightness and
 * can pull the brighter values back.
 *
 * Rows are streamed in strips from [rows] (y0, count -> RGBA floats, top row first),
 * so a 12 MP picture never sits in memory as floats all at once.
 */
object DngWriter {
    private const val STRIP = 128
    private const val HEADROOM = 2

    private class Entry(val tag: Int, val type: Int, val count: Int, var data: ByteArray)

    /** An EXIF tag for the DNG's EXIF IFD, built with [ascii] / [rational] / ... below. */
    class Tag internal constructor(val tag: Int, val type: Int, val count: Int, val data: ByteArray)
    fun asciiTag(tag: Int, s: String) = ascii(s).let { Tag(tag, ASCII, it.size, it) }
    fun shortTag(tag: Int, vararg v: Int) = Tag(tag, SHORT, v.size, shorts(*v))
    /** Unsigned rationals as exact fractions (num, den pairs). */
    fun rationalTag(tag: Int, vararg nd: Long) = Tag(tag, RATIONAL, nd.size / 2, le(nd.size * 4).apply { nd.forEach { putInt(it.toInt()) } }.array())
    fun srationalTag(tag: Int, vararg nd: Long) = Tag(tag, SRATIONAL, nd.size / 2, le(nd.size * 4).apply { nd.forEach { putInt(it.toInt()) } }.array())
    fun bytesTag(tag: Int, v: ByteArray) = Tag(tag, 7, v.size, v)          // UNDEFINED
    private const val BYTE = 1; private const val ASCII = 2; private const val SHORT = 3; private const val LONG = 4
    private const val RATIONAL = 5; private const val SRATIONAL = 10
    private fun le(n: Int) = ByteBuffer.allocate(n).order(ByteOrder.LITTLE_ENDIAN)
    private fun shorts(vararg v: Int) = le(v.size * 2).apply { v.forEach { putShort(it.toShort()) } }.array()
    private fun longs(vararg v: Int) = le(v.size * 4).apply { v.forEach { putInt(it) } }.array()
    private fun ascii(s: String) = (s + "\u0000").toByteArray(Charsets.US_ASCII)
    private fun srational(vararg v: Float) = le(v.size * 8).apply { v.forEach { putInt((it * 10000).roundToInt()); putInt(10000) } }.array()
    private fun rational(vararg v: Float) = srational(*v)

    /** An IFD's entries; laid out by [layout] once the places of everything are known. */
    private class Ifd {
        val entries = ArrayList<Entry>()
        fun add(tag: Int, type: Int, count: Int, data: ByteArray) { entries += Entry(tag, type, count, data) }
        fun ascii(tag: Int, s: String) = DngWriter.ascii(s).let { add(tag, ASCII, it.size, it) }
        fun set(tag: Int, data: ByteArray) { entries.first { it.tag == tag }.data = data }
        /** Bytes of the IFD itself plus its out-of-line values. */
        fun size(): Int = 2 + entries.size * 12 + 4 + entries.sumOf { if (it.data.size > 4) it.data.size + (it.data.size and 1) else 0 }
        fun bytes(at: Int, next: Int): ByteArray {
            entries.sortBy { it.tag }
            val b = le(size())
            var extra = at + 2 + entries.size * 12 + 4
            b.putShort(entries.size.toShort())
            val tail = java.io.ByteArrayOutputStream()
            for (e in entries) {
                b.putShort(e.tag.toShort()); b.putShort(e.type.toShort()); b.putInt(e.count)
                if (e.data.size <= 4) { b.put(e.data); repeat(4 - e.data.size) { b.put(0) } }
                else { b.putInt(extra); tail.write(e.data); if (e.data.size and 1 == 1) tail.write(0); extra += e.data.size + (e.data.size and 1) }
            }
            b.putInt(next)
            b.put(tail.toByteArray())
            return b.array()
        }
    }

    fun write(file: File, w: Int, h: Int, make: String, model: String, software: String, preview: Bitmap? = null,
              description: String = "", exif: List<Tag> = emptyList(), serial: String = "",
              rows: (y0: Int, count: Int, into: ByteBuffer) -> Unit) {
        val stripCount = (h + STRIP - 1) / STRIP
        val stripBytes = IntArray(stripCount) { minOf(STRIP, h - it * STRIP) * w * 6 }
        val date = SimpleDateFormat("yyyy:MM:dd HH:mm:ss", Locale.US).format(Date())

        // the thumbnail (IFD 0) and the preview, from the print
        val src = preview
        val tw: Int; val th: Int; val thumb: ByteArray
        if (src != null) {
            val ts = 256f / maxOf(src.width, src.height)
            val t = Bitmap.createScaledBitmap(src, maxOf(1, (src.width * ts).roundToInt()), maxOf(1, (src.height * ts).roundToInt()), true)
            tw = t.width; th = t.height
            val px = IntArray(tw * th); t.getPixels(px, 0, tw, 0, 0, tw, th)
            thumb = ByteArray(tw * th * 3); for (i in px.indices) { thumb[i * 3] = (px[i] shr 16).toByte(); thumb[i * 3 + 1] = (px[i] shr 8).toByte(); thumb[i * 3 + 2] = px[i].toByte() }
            if (t !== src) t.recycle()
        } else { tw = 1; th = 1; thumb = ByteArray(3) }
        val jpeg = src?.let { b -> java.io.ByteArrayOutputStream().also { b.compress(Bitmap.CompressFormat.JPEG, 90, it) }.toByteArray() }

        // ---- IFD 0: the thumbnail and what describes the picture ----
        val ifd0 = Ifd().apply {
            add(254, LONG, 1, longs(1))                                // NewSubfileType: a reduced image
            add(256, LONG, 1, longs(tw)); add(257, LONG, 1, longs(th))
            add(258, SHORT, 3, shorts(8, 8, 8)); add(259, SHORT, 1, shorts(1)); add(262, SHORT, 1, shorts(2))   // RGB
            ascii(271, make); ascii(272, model)
            add(273, LONG, 1, longs(0))                                // StripOffsets: filled in below
            add(274, SHORT, 1, shorts(1))                              // upright already
            add(277, SHORT, 1, shorts(3)); add(278, LONG, 1, longs(th)); add(279, LONG, 1, longs(thumb.size)); add(284, SHORT, 1, shorts(1))
            ascii(305, software); ascii(306, date)
            if (description.isNotEmpty()) ascii(270, description)
            if (exif.isNotEmpty()) add(34665, LONG, 1, longs(0))      // the EXIF IFD: filled in below
            add(330, LONG, if (jpeg != null) 2 else 1, ByteArray(if (jpeg != null) 8 else 4))   // SubIFDs: filled in below
            add(50706, BYTE, 4, byteArrayOf(1, 4, 0, 0))               // DNGVersion
            add(50707, BYTE, 4, byteArrayOf(1, 1, 0, 0))               // DNGBackwardVersion: integer LinearRaw reads from 1.1 on
            ascii(50708, if (model.startsWith(make)) model else "$make $model")   // UniqueCameraModel
            if (serial.isNotEmpty()) ascii(50735, serial)               // CameraSerialNumber
            // ColorMatrix1: XYZ (D65) -> the data's space, linear sRGB.
            add(50721, SRATIONAL, 9, srational(3.2406f, -1.5372f, -0.4986f, -0.9689f, 1.8758f, 0.0415f, 0.0557f, -0.2040f, 1.0570f))
            add(50728, RATIONAL, 3, rational(1f, 1f, 1f))              // AsShotNeutral: already balanced
            add(50730, SRATIONAL, 1, srational(HEADROOM.toFloat()))    // BaselineExposure: diffuse white back to 1.0
            add(50778, SHORT, 1, shorts(21))                           // CalibrationIlluminant1: D65
            // ForwardMatrix1: white-balanced data -> XYZ D50 (linear sRGB, Bradford-adapted).
            add(50964, SRATIONAL, 9, srational(0.4361f, 0.3851f, 0.1431f, 0.2225f, 0.7169f, 0.0606f, 0.0139f, 0.0971f, 0.7141f))
        }
        // ---- the picture ----
        val raw = Ifd().apply {
            add(254, LONG, 1, longs(0))                                // the main image
            add(256, LONG, 1, longs(w)); add(257, LONG, 1, longs(h))
            add(258, SHORT, 3, shorts(16, 16, 16)); add(259, SHORT, 1, shorts(1))
            add(262, SHORT, 1, shorts(34892))                          // LinearRaw
            add(273, LONG, stripCount, ByteArray(stripCount * 4))      // StripOffsets: filled in below
            add(277, SHORT, 1, shorts(3)); add(278, LONG, 1, longs(STRIP)); add(279, LONG, stripCount, longs(*stripBytes))
            add(284, SHORT, 1, shorts(1))
            add(339, SHORT, 3, shorts(1, 1, 1))                        // SampleFormat: unsigned integers
            add(50717, LONG, 3, longs(65535, 65535, 65535))            // WhiteLevel
        }
        // ---- the preview: the print, as a JPEG ----
        val prev = jpeg?.let { j -> Ifd().apply {
            add(254, LONG, 1, longs(1))
            add(256, LONG, 1, longs(src!!.width)); add(257, LONG, 1, longs(src.height))
            add(258, SHORT, 3, shorts(8, 8, 8)); add(259, SHORT, 1, shorts(7))   // JPEG
            add(262, SHORT, 1, shorts(6))                              // YCbCr
            add(273, LONG, 1, longs(0)); add(277, SHORT, 1, shorts(3)); add(278, LONG, 1, longs(src.height)); add(279, LONG, 1, longs(j.size))
            add(284, SHORT, 1, shorts(1))
            add(50970, LONG, 1, longs(2))                              // PreviewColorSpace: 2 = sRGB (1 is gray gamma 2.2)
        } }

        // ---- the EXIF IFD: the shot's settings ----
        val ex = if (exif.isEmpty()) null else Ifd().apply { for (t in exif) add(t.tag, t.type, t.count, t.data) }

        // where everything goes: header, IFD 0, the raw IFD, the preview IFD, the EXIF IFD, thumbnail, preview JPEG, pixels
        val at0 = 8
        val atRaw = at0 + ifd0.size(); val atPrev = atRaw + raw.size()
        val atEx = atPrev + (prev?.size() ?: 0)
        val atThumb = atEx + (ex?.size() ?: 0)
        val atJpeg = atThumb + thumb.size + (thumb.size and 1)
        val atPix = atJpeg + (jpeg?.let { it.size + (it.size and 1) } ?: 0)
        ifd0.set(273, longs(atThumb))
        if (ex != null) ifd0.set(34665, longs(atEx))
        ifd0.set(330, if (prev != null) longs(atRaw, atPrev) else longs(atRaw))
        prev?.set(273, longs(atJpeg))
        val offsets = IntArray(stripCount); var o = atPix
        for (i in 0 until stripCount) { offsets[i] = o; o += stripBytes[i] }
        raw.set(273, longs(*offsets))

        BufferedOutputStream(file.outputStream(), 1 shl 20).use { out ->
            out.write(le(8).apply { put('I'.code.toByte()); put('I'.code.toByte()); putShort(42); putInt(at0) }.array())
            out.write(ifd0.bytes(at0, 0))
            out.write(raw.bytes(atRaw, 0))
            prev?.let { out.write(it.bytes(atPrev, 0)) }
            ex?.let { out.write(it.bytes(atEx, 0)) }
            out.write(thumb); if (thumb.size and 1 == 1) out.write(0)
            jpeg?.let { out.write(it); if (it.size and 1 == 1) out.write(0) }
            writePixels(out, w, h, rows)
        }
    }

    private fun writePixels(out: OutputStream, w: Int, h: Int, rows: (Int, Int, ByteBuffer) -> Unit) {
        val fbuf = ByteBuffer.allocateDirect(w * STRIP * 16).order(ByteOrder.nativeOrder())
        val obuf = ByteArray(w * STRIP * 6)
        val scale = (65535 shr HEADROOM).toFloat()
        var y = 0
        while (y < h) {
            val n = minOf(STRIP, h - y)
            rows(y, n, fbuf)
            val fb = fbuf.asFloatBuffer()
            var k = 0
            for (i in 0 until w * n) {
                for (c in 0..2) {
                    val f = fb.get(i * 4 + c)
                    val v = if (f.isNaN()) 0 else (f * scale + 0.5f).toInt().coerceIn(0, 65535)
                    obuf[k++] = (v and 0xFF).toByte(); obuf[k++] = (v shr 8).toByte()
                }
            }
            out.write(obuf, 0, k)
            y += n
        }
    }
}
