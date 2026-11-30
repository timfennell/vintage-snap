import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

/// A linear DNG of the print in high dynamic range (Android DngWriter, a6200cb): three 16-bit
/// samples a pixel (LinearRaw, so no demosaic), linear sRGB primaries with a D65 white, the lens
/// and the film in it (linear_out: the stock's colour, contrast, grain, halation) but not squeezed
/// into a print's range. Editable as a raw file in Lightroom, Camera Raw, Snapseed, darktable and the like.
///
/// Laid out as a camera's DNG is, for the readers that only know those (Snapseed among them):
///  - IFD 0: a small RGB thumbnail, and the colour tags
///  - its first SubIFD: the picture, 16-bit unsigned integers (floats are DNG 1.4 only, and many
///    readers refuse them)
///  - its second: the print as a JPEG preview, full size
///
/// Highlights are kept up to `headroom` stops over diffuse white: 1.0 is written at 65535 >> headroom
/// and BaselineExposure brings it back up, so a converter opens it at the print's brightness and
/// can pull the brighter values back.
enum LinearDNG {
    private static let strip = 128
    private static let headroom = 2

    private struct Entry { let tag: UInt16; let type: UInt16; let count: UInt32; var data: [UInt8] }
    private static let BYTE: UInt16 = 1, ASCII: UInt16 = 2, SHORT: UInt16 = 3, LONG: UInt16 = 4, RATIONAL: UInt16 = 5, SRATIONAL: UInt16 = 10
    private static func le16(_ v: UInt16) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
    private static func le32(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
    private static func shorts(_ v: [Int]) -> [UInt8] { v.flatMap { le16(UInt16($0)) } }
    private static func longs(_ v: [Int]) -> [UInt8] { v.flatMap { le32(UInt32($0)) } }
    private static func asciiBytes(_ s: String) -> [UInt8] { Array(s.utf8.filter { $0 >= 32 && $0 < 127 }) + [0] }
    private static func srational(_ v: [Float]) -> [UInt8] { v.flatMap { le32(UInt32(bitPattern: Int32(($0 * 10000).rounded()))) + le32(10000) } }

    /// An EXIF tag for the DNG's EXIF IFD (Android 10e95c9 DngWriter.Tag).
    struct Tag {
        fileprivate let tag: UInt16, type: UInt16, count: Int, data: [UInt8]
        static func ascii(_ tag: UInt16, _ s: String) -> Tag { let b = LinearDNG.asciiBytes(s); return Tag(tag: tag, type: 2, count: b.count, data: b) }
        static func short(_ tag: UInt16, _ v: [Int]) -> Tag { Tag(tag: tag, type: 3, count: v.count, data: LinearDNG.shorts(v)) }
        /// Unsigned rationals as exact fractions (num, den pairs).
        static func rational(_ tag: UInt16, _ nd: [Int]) -> Tag { Tag(tag: tag, type: 5, count: nd.count / 2, data: nd.flatMap { LinearDNG.le32(UInt32(truncatingIfNeeded: $0)) }) }
        static func srational(_ tag: UInt16, _ nd: [Int]) -> Tag { Tag(tag: tag, type: 10, count: nd.count / 2, data: nd.flatMap { LinearDNG.le32(UInt32(bitPattern: Int32(truncatingIfNeeded: $0))) }) }
        static func bytes(_ tag: UInt16, _ v: [UInt8]) -> Tag { Tag(tag: tag, type: 7, count: v.count, data: v) }   // UNDEFINED
    }

    /// An IFD's entries; laid out once the places of everything are known.
    private struct Ifd {
        var entries: [Entry] = []
        mutating func add(_ tag: UInt16, _ type: UInt16, _ count: Int, _ data: [UInt8]) { entries.append(Entry(tag: tag, type: type, count: UInt32(count), data: data)) }
        mutating func ascii(_ tag: UInt16, _ s: String) { let b = LinearDNG.asciiBytes(s); add(tag, LinearDNG.ASCII, b.count, b) }
        mutating func set(_ tag: UInt16, _ data: [UInt8]) { if let i = entries.firstIndex(where: { $0.tag == tag }) { entries[i].data = data } }
        /// Bytes of the IFD itself plus its out-of-line values.
        var size: Int { 2 + entries.count * 12 + 4 + entries.reduce(0) { $0 + ($1.data.count > 4 ? $1.data.count + ($1.data.count & 1) : 0) } }
        func bytes(at: Int, next: Int) -> [UInt8] {
            let es = entries.sorted { $0.tag < $1.tag }
            var b: [UInt8] = LinearDNG.le16(UInt16(es.count)), tail: [UInt8] = []
            var extra = at + 2 + es.count * 12 + 4
            for e in es {
                b += LinearDNG.le16(e.tag) + LinearDNG.le16(e.type) + LinearDNG.le32(e.count)
                if e.data.count <= 4 { b += e.data + [UInt8](repeating: 0, count: 4 - e.data.count) }
                else {
                    b += LinearDNG.le32(UInt32(extra)); tail += e.data
                    if e.data.count & 1 == 1 { tail.append(0) }
                    extra += e.data.count + (e.data.count & 1)
                }
            }
            return b + LinearDNG.le32(UInt32(next)) + tail
        }
    }

    /// `mask`: a roll end, applied to the linear picture as to the print (Android 0.1.22).
    /// `preview`: the finished print (after the roll end), for the thumbnail and the JPEG preview.
    /// `description` and `exif`: the shot's settings (ShotRecord), in IFD 0 and an EXIF IFD.
    static func write(_ tex: MTLTexture, to url: URL, mask: RollEnds.Mask? = nil, preview: CGImage? = nil,
                      make: String, model: String, software: String, description: String = "", exif: [Tag] = [], serial: String = "") throws {
        let w = tex.width, h = tex.height
        let stripCount = (h + strip - 1) / strip
        let stripBytes = (0..<stripCount).map { min(strip, h - $0 * strip) * w * 6 }
        let date: String = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"; return f.string(from: Date()) }()

        // the thumbnail (IFD 0) and the preview, from the print
        var tw = 1, th = 1, thumb = [UInt8](repeating: 0, count: 3)
        if let src = preview, let t = Thumbs.fit(src, 256) {
            tw = t.width; th = t.height
            var rgba = [UInt8](repeating: 0, count: tw * th * 4)
            rgba.withUnsafeMutableBytes { p in
                CGContext(data: p.baseAddress, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: tw * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.draw(t, in: CGRect(x: 0, y: 0, width: tw, height: th))
            }
            thumb = [UInt8](repeating: 0, count: tw * th * 3)
            for i in 0..<(tw * th) { thumb[i * 3] = rgba[i * 4]; thumb[i * 3 + 1] = rgba[i * 4 + 1]; thumb[i * 3 + 2] = rgba[i * 4 + 2] }
        }
        let jpeg: [UInt8]? = preview.flatMap { img in
            let d = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            return CGImageDestinationFinalize(dest) ? [UInt8](d as Data) : nil
        }

        // ---- IFD 0: the thumbnail and what describes the picture ----
        var ifd0 = Ifd()
        ifd0.add(254, LONG, 1, longs([1]))                                    // NewSubfileType: a reduced image
        ifd0.add(256, LONG, 1, longs([tw])); ifd0.add(257, LONG, 1, longs([th]))
        ifd0.add(258, SHORT, 3, shorts([8, 8, 8])); ifd0.add(259, SHORT, 1, shorts([1])); ifd0.add(262, SHORT, 1, shorts([2]))   // RGB
        ifd0.ascii(271, make); ifd0.ascii(272, model)
        ifd0.add(273, LONG, 1, longs([0]))                                    // StripOffsets: below
        ifd0.add(274, SHORT, 1, shorts([1]))                                  // upright already
        ifd0.add(277, SHORT, 1, shorts([3])); ifd0.add(278, LONG, 1, longs([th])); ifd0.add(279, LONG, 1, longs([thumb.count])); ifd0.add(284, SHORT, 1, shorts([1]))
        ifd0.ascii(305, software); ifd0.ascii(306, date)
        if !description.isEmpty { ifd0.ascii(270, description) }
        if !exif.isEmpty { ifd0.add(34665, LONG, 1, longs([0])) }            // the EXIF IFD: below
        ifd0.add(330, LONG, jpeg != nil ? 2 : 1, [UInt8](repeating: 0, count: jpeg != nil ? 8 : 4))   // SubIFDs: below
        ifd0.add(50706, BYTE, 4, [1, 4, 0, 0])                                // DNGVersion
        ifd0.add(50707, BYTE, 4, [1, 1, 0, 0])                                // DNGBackwardVersion: integer LinearRaw reads from 1.1 on
        ifd0.ascii(50708, model.hasPrefix(make) ? model : "\(make) \(model)") // UniqueCameraModel
        if !serial.isEmpty { ifd0.ascii(50735, serial) }                     // CameraSerialNumber
        // ColorMatrix1: XYZ (D65) -> the data's space, linear sRGB
        ifd0.add(50721, SRATIONAL, 9, srational([3.2406, -1.5372, -0.4986, -0.9689, 1.8758, 0.0415, 0.0557, -0.2040, 1.0570]))
        ifd0.add(50728, RATIONAL, 3, srational([1, 1, 1]))                    // AsShotNeutral: already balanced
        ifd0.add(50730, SRATIONAL, 1, srational([Float(headroom)]))          // BaselineExposure: diffuse white back to 1.0
        ifd0.add(50778, SHORT, 1, shorts([21]))                               // CalibrationIlluminant1: D65
        // ForwardMatrix1: white-balanced data -> XYZ D50 (linear sRGB, Bradford-adapted)
        ifd0.add(50964, SRATIONAL, 9, srational([0.4361, 0.3851, 0.1431, 0.2225, 0.7169, 0.0606, 0.0139, 0.0971, 0.7141]))
        // ---- the picture ----
        var raw = Ifd()
        raw.add(254, LONG, 1, longs([0]))                                     // the main image
        raw.add(256, LONG, 1, longs([w])); raw.add(257, LONG, 1, longs([h]))
        raw.add(258, SHORT, 3, shorts([16, 16, 16])); raw.add(259, SHORT, 1, shorts([1]))
        raw.add(262, SHORT, 1, shorts([34892]))                               // LinearRaw
        raw.add(273, LONG, stripCount, [UInt8](repeating: 0, count: stripCount * 4))   // StripOffsets: below
        raw.add(277, SHORT, 1, shorts([3])); raw.add(278, LONG, 1, longs([strip])); raw.add(279, LONG, stripCount, longs(stripBytes))
        raw.add(284, SHORT, 1, shorts([1]))
        raw.add(339, SHORT, 3, shorts([1, 1, 1]))                             // SampleFormat: unsigned integers
        raw.add(50717, LONG, 3, longs([65535, 65535, 65535]))                 // WhiteLevel
        // ---- the preview: the print, as a JPEG ----
        var prev: Ifd? = nil
        if let j = jpeg, let src = preview {
            var p = Ifd()
            p.add(254, LONG, 1, longs([1]))
            p.add(256, LONG, 1, longs([src.width])); p.add(257, LONG, 1, longs([src.height]))
            p.add(258, SHORT, 3, shorts([8, 8, 8])); p.add(259, SHORT, 1, shorts([7]))   // JPEG
            p.add(262, SHORT, 1, shorts([6]))                                 // YCbCr
            p.add(273, LONG, 1, longs([0])); p.add(277, SHORT, 1, shorts([3])); p.add(278, LONG, 1, longs([src.height])); p.add(279, LONG, 1, longs([j.count]))
            p.add(284, SHORT, 1, shorts([1]))
            p.add(50970, LONG, 1, longs([2]))                                 // PreviewColorSpace: sRGB (a LONG; 1 would be gray gamma 2.2)
            prev = p
        }

        // ---- the EXIF IFD: the shot's settings ----
        var ex: Ifd? = nil
        if !exif.isEmpty { var e = Ifd(); for t in exif { e.add(t.tag, t.type, t.count, t.data) }; ex = e }

        // where everything goes: header, IFD 0, the raw IFD, the preview IFD, the EXIF IFD, thumbnail, preview JPEG, pixels
        let at0 = 8
        let atRaw = at0 + ifd0.size, atPrev = atRaw + raw.size
        let atEx = atPrev + (prev?.size ?? 0)
        let atThumb = atEx + (ex?.size ?? 0)
        if ex != nil { ifd0.set(34665, longs([atEx])) }
        let atJpeg = atThumb + thumb.count + (thumb.count & 1)
        let atPix = atJpeg + (jpeg.map { $0.count + ($0.count & 1) } ?? 0)
        ifd0.set(273, longs([atThumb]))
        ifd0.set(330, prev != nil ? longs([atRaw, atPrev]) : longs([atRaw]))
        prev?.set(273, longs([atJpeg]))
        var o = atPix
        raw.set(273, longs(stripBytes.map { b -> Int in defer { o += b }; return o }))

        var out = Data(capacity: atPix + w * h * 6)
        out += [0x49, 0x49] + le16(42) + le32(UInt32(at0))
        out += ifd0.bytes(at: at0, next: 0)
        out += raw.bytes(at: atRaw, next: 0)
        if let p = prev { out += p.bytes(at: atPrev, next: 0) }
        if let e = ex { out += e.bytes(at: atEx, next: 0) }
        out += thumb; if thumb.count & 1 == 1 { out.append(0) }
        if let j = jpeg { out += j; if j.count & 1 == 1 { out.append(0) } }
        guard out.count == atPix else { throw NSError(domain: "LinearDNG", code: 1, userInfo: [NSLocalizedDescriptionKey: "layout off"]) }
        // the pixels, row by row from the half-float texture, as 16-bit integers
        let scale = Float(65535 >> headroom)
        var row = [Float16](repeating: 0, count: w * 4)
        var bytes = [UInt8](repeating: 0, count: w * 6)
        for y in 0..<h {
            row.withUnsafeMutableBytes { tex.getBytes($0.baseAddress!, bytesPerRow: w * 8, from: MTLRegionMake2D(0, y, w, 1), mipmapLevel: 0) }
            for x in 0..<w {
                var v3 = SIMD3(Float(row[x * 4]), Float(row[x * 4 + 1]), Float(row[x * 4 + 2]))
                mask?.applyLinear(x, y, &v3)
                for c in 0..<3 {
                    let f = v3[c]
                    let v = f.isNaN ? 0 : UInt16(min(max(f * scale + 0.5, 0), 65535))
                    bytes[(x * 3 + c) * 2] = UInt8(v & 0xff); bytes[(x * 3 + c) * 2 + 1] = UInt8(v >> 8)
                }
            }
            out.append(contentsOf: bytes)
        }
        try out.write(to: url)
    }
}
