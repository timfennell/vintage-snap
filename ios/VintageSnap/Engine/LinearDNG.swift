import Foundation
import Metal

/// A linear DNG of the print in high dynamic range (Android 0.1.9 DngWriter): three 16-bit half
/// float samples a pixel (LinearRaw, no demosaic, as Vintage Click's DNG.swift), linear sRGB
/// primaries with a D65 white, the lens and the film in it (linear_out: the stock's colour,
/// contrast, grain, halation) but not squeezed into a print's range. 1.0 is diffuse white and
/// brighter values are kept as they are (a half float reaches 65504). Editable as a raw file in
/// Lightroom, Camera Raw, darktable and the like.
enum LinearDNG {
    private static let strip = 128

    /// `mask`: a roll end, applied to the linear picture as to the print (Android 0.1.22).
    static func write(_ tex: MTLTexture, to url: URL, mask: RollEnds.Mask? = nil, make: String, model: String, software: String) throws {
        let w = tex.width, h = tex.height
        let stripCount = (h + strip - 1) / strip
        let stripBytes = (0..<stripCount).map { min(strip, h - $0 * strip) * w * 6 }

        struct Entry { let tag: UInt16; let type: UInt16; let count: UInt32; var data: [UInt8] }
        func le16(_ v: UInt16) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
        func le32(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
        func shorts(_ v: [Int]) -> [UInt8] { v.flatMap { le16(UInt16($0)) } }
        func longs(_ v: [Int]) -> [UInt8] { v.flatMap { le32(UInt32($0)) } }
        func ascii(_ s: String) -> [UInt8] { Array(s.utf8.filter { $0 >= 32 && $0 < 127 }) + [0] }
        func srational(_ v: [Float]) -> [UInt8] { v.flatMap { le32(UInt32(bitPattern: Int32(($0 * 10000).rounded()))) + le32(10000) } }
        let SHORT: UInt16 = 3, LONG: UInt16 = 4, ASCII: UInt16 = 2, BYTE: UInt16 = 1, RATIONAL: UInt16 = 5, SRATIONAL: UInt16 = 10
        let date: String = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"; return f.string(from: Date()) }()
        let ucm = "\(make) \(model)"
        var entries: [Entry] = [
            Entry(tag: 254, type: LONG, count: 1, data: longs([0])),                  // NewSubfileType: the main image
            Entry(tag: 256, type: LONG, count: 1, data: longs([w])),
            Entry(tag: 257, type: LONG, count: 1, data: longs([h])),
            Entry(tag: 258, type: SHORT, count: 3, data: shorts([16, 16, 16])),       // BitsPerSample
            Entry(tag: 259, type: SHORT, count: 1, data: shorts([1])),                // no compression
            Entry(tag: 262, type: SHORT, count: 1, data: shorts([34892])),            // LinearRaw
            Entry(tag: 271, type: ASCII, count: UInt32(ascii(make).count), data: ascii(make)),
            Entry(tag: 272, type: ASCII, count: UInt32(ascii(model).count), data: ascii(model)),
            Entry(tag: 273, type: LONG, count: UInt32(stripCount), data: [UInt8](repeating: 0, count: stripCount * 4)),   // StripOffsets: below
            Entry(tag: 274, type: SHORT, count: 1, data: shorts([1])),                // upright already
            Entry(tag: 277, type: SHORT, count: 1, data: shorts([3])),                // SamplesPerPixel
            Entry(tag: 278, type: LONG, count: 1, data: longs([strip])),              // RowsPerStrip
            Entry(tag: 279, type: LONG, count: UInt32(stripCount), data: longs(stripBytes)),
            Entry(tag: 284, type: SHORT, count: 1, data: shorts([1])),                // chunky
            Entry(tag: 339, type: SHORT, count: 3, data: shorts([3, 3, 3])),          // SampleFormat: IEEE float
            Entry(tag: 305, type: ASCII, count: UInt32(ascii(software).count), data: ascii(software)),
            Entry(tag: 306, type: ASCII, count: UInt32(ascii(date).count), data: ascii(date)),
            Entry(tag: 50706, type: BYTE, count: 4, data: [1, 4, 0, 0]),              // DNGVersion
            Entry(tag: 50707, type: BYTE, count: 4, data: [1, 4, 0, 0]),              // DNGBackwardVersion: float data needs 1.4
            Entry(tag: 50708, type: ASCII, count: UInt32(ascii(ucm).count), data: ascii(ucm)),
            Entry(tag: 50717, type: LONG, count: 3, data: longs([1, 1, 1])),               // WhiteLevel: 1.0 for float data (brighter is kept)
            // ColorMatrix1: XYZ (D65) -> the data's space, linear sRGB
            Entry(tag: 50721, type: SRATIONAL, count: 9, data: srational([3.2406, -1.5372, -0.4986, -0.9689, 1.8758, 0.0415, 0.0557, -0.2040, 1.0570])),
            Entry(tag: 50728, type: RATIONAL, count: 3, data: srational([1, 1, 1])),  // AsShotNeutral: already balanced
            Entry(tag: 50730, type: SRATIONAL, count: 1, data: srational([0])),       // BaselineExposure
            Entry(tag: 50778, type: SHORT, count: 1, data: shorts([21])),             // CalibrationIlluminant1: D65
            // ForwardMatrix1: white-balanced data -> XYZ D50 (linear sRGB, Bradford-adapted)
            Entry(tag: 50964, type: SRATIONAL, count: 9, data: srational([0.4361, 0.3851, 0.1431, 0.2225, 0.7169, 0.0606, 0.0139, 0.0971, 0.7141])),
        ]
        entries.sort { $0.tag < $1.tag }

        let ifdStart = 8, ifdSize = 2 + entries.count * 12 + 4
        var extra = ifdStart + ifdSize
        var extraOffsets: [UInt16: Int] = [:]
        for e in entries where e.data.count > 4 { extraOffsets[e.tag] = extra; extra += e.data.count + (e.data.count & 1) }
        var o = extra
        let offsets = stripBytes.map { b -> Int in defer { o += b }; return o }
        if let i = entries.firstIndex(where: { $0.tag == 273 }) { entries[i].data = longs(offsets) }

        var out = Data(capacity: extra + w * h * 6)
        out += [0x49, 0x49] + le16(42) + le32(UInt32(ifdStart))
        out += le16(UInt16(entries.count))
        for e in entries {
            out += le16(e.tag) + le16(e.type) + le32(e.count)
            if e.data.count <= 4 { out += e.data + [UInt8](repeating: 0, count: 4 - e.data.count) } else { out += le32(UInt32(extraOffsets[e.tag]!)) }
        }
        out += le32(0)                                                                // no next IFD
        for e in entries where e.data.count > 4 { out += e.data; if e.data.count & 1 == 1 { out.append(0) } }
        // the pixels, row by row from the half-float texture, as half floats
        var row = [Float16](repeating: 0, count: w * 4)
        var bytes = [UInt8](repeating: 0, count: w * 6)
        for y in 0..<h {
            row.withUnsafeMutableBytes { tex.getBytes($0.baseAddress!, bytesPerRow: w * 8, from: MTLRegionMake2D(0, y, w, 1), mipmapLevel: 0) }
            for x in 0..<w { for c in 0..<3 {
                var f = Float(row[x * 4 + c])
                if let m = mask {
                    var v3 = SIMD3(Float(row[x * 4]), Float(row[x * 4 + 1]), Float(row[x * 4 + 2]))
                    m.applyLinear(x, y, &v3)
                    f = v3[c]
                }
                let v = Float16(f.isNaN ? 0 : min(max(f, 0), 65504)).bitPattern
                bytes[(x * 3 + c) * 2] = UInt8(v & 0xff); bytes[(x * 3 + c) * 2 + 1] = UInt8(v >> 8)
            } }
            out.append(contentsOf: bytes)
        }
        try out.write(to: url)
    }
}
