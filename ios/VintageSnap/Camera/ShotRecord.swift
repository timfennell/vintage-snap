import Foundation
import ImageIO

extension CameraModel {
    /// The camera itself, as Vintage Snap's frames name it (Android 2f1022e CameraModel): the Ohi Kor
    /// S3 (1977), the S2's successor in Vintage Click's line. Make, model and serial go on every
    /// print and DNG.
    static let ohiKorS3 = CameraModel(make: "Ohi Kor", model: "S3", serial: "7704318", year: 1977)
}

/// A small ordered JSON value: the shot record keeps its keys in the order Android writes them,
/// and numbers in their shortest form (JSONSerialization may print 0.1 as 0.10000000000000001).
enum JSONValue: Sendable {
    case obj([(String, JSONValue)]), arr([JSONValue]), num(Double), int(Int), str(String), bool(Bool), null

    /// Rounded to `d` decimals.
    static func r(_ v: Float, _ d: Int = 3) -> JSONValue {
        let p = pow(10.0, Double(d)); return .num((Double(v) * p).rounded() / p)
    }

    var text: String {
        switch self {
        case .obj(let kv): return "{" + kv.map { JSONValue.quote($0.0) + ":" + $0.1.text }.joined(separator: ",") + "}"
        case .arr(let a): return "[" + a.map(\.text).joined(separator: ",") + "]"
        case .num(let v): return v.isFinite ? (v == v.rounded() && abs(v) < 1e15 ? String(Int64(v)) : String(v)) : "null"
        case .int(let v): return String(v)
        case .str(let s): return JSONValue.quote(s)
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        }
    }
    /// Quoted, with anything outside printable ASCII \u-escaped (EXIF text is ASCII).
    static func quote(_ s: String) -> String {
        var o = "\""
        for u in s.utf16 {
            switch u {
            case 0x22: o += "\\\""
            case 0x5C: o += "\\\\"
            case 0x2F: o += "/"
            case 32...126: o += String(UnicodeScalar(UInt8(u)))
            default: o += String(format: "\\u%04x", u)
            }
        }
        return o + "\""
    }
    mutating func set(_ key: String, _ v: JSONValue) {
        guard case .obj(var kv) = self else { return }
        if let i = kv.firstIndex(where: { $0.0 == key }) { kv[i].1 = v } else { kv.append((key, v)) }
        self = .obj(kv)
    }
}

/// Everything set on the camera for a frame, as it was at the shutter (Android 10e95c9
/// Body.shotRecord): written into the print and its DNG as EXIF (Vintage Click's PhotoMetadata
/// tags) and, in full, as JSON in the user comment. Only the app's own made-up names, never what a
/// lens or film was inspired by. roll / frame / stock / push / bw / label stay at the top: the light
/// table reads the frame back from them (PrintNote).
struct ShotRecord: Sendable {
    var json: JSONValue
    let lensName: String, focalMM: Float, maxAperture: Float
    let fNumber: Float, shutterSeconds: Float, ratedISO: Int, exposureStops: Float
    let stockName: String, push: Int, filterName: String?
    let taken: Date
    /// Where the development focused (m), once developed.
    var developedM: Float = 0

    static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    /// EXIF text: "·" as "-", and nothing outside printable ASCII.
    static func ascii(_ t: String) -> String {
        String(t.replacingOccurrences(of: "·", with: "-").replacingOccurrences(of: "°", with: " ").replacingOccurrences(of: "×", with: "x")
            .unicodeScalars.filter { $0.value >= 32 && $0.value <= 126 }.map(Character.init))
    }

    var software: String { Self.ascii("Vintage Snap" + (Self.appVersion.isEmpty ? "" : " \(Self.appVersion)") + " (\(stockName))") }
    var description: String {
        Self.ascii(String(format: "%@%@ at f/%.1f, focused %.2f m, on %@%@", lensName, filterName.map { " + " + $0 } ?? "", fNumber, developedM, stockName,
                          push != 0 ? String(format: " (push %+d)", push) : ""))
    }
    /// The record with what the development measured: the user comment.
    var recordText: String {
        var j = json
        j.set("camera", .obj([("make", .str(CameraModel.ohiKorS3.make)), ("model", .str(CameraModel.ohiKorS3.model)),
                              ("serial", .str(CameraModel.ohiKorS3.serial)), ("year", .int(CameraModel.ohiKorS3.year))]))
        j.set("developed", .obj([("focusM", .r(developedM, 3))]))
        return j.text
    }
    private static let exifDate: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"; return f
    }()
    var exifDateText: String { Self.exifDate.string(from: taken) }
    /// An exposure time as EXIF writes it: 1/250, or 20/10 for long ones.
    var exposureFraction: (Int, Int) {
        let t = shutterSeconds
        return t <= 0 ? (0, 1) : (t < 1 ? (1, Int((1 / Double(t)).rounded())) : (Int((Double(t) * 10).rounded()), 10))
    }
    private var lensMake: String { Self.ascii(String(lensName.split(separator: " ").first ?? "")) }

    /// The print's EXIF and TIFF properties, for CGImageDestination.
    var printProperties: [CFString: Any] {
        let date = exifDateText
        let (en, ed) = exposureFraction
        var exif: [CFString: Any] = [
            kCGImagePropertyExifUserComment: recordText,
            kCGImagePropertyExifDateTimeOriginal: date,
            kCGImagePropertyExifDateTimeDigitized: date,
            kCGImagePropertyExifLensMake: lensMake,
            kCGImagePropertyExifLensModel: Self.ascii(lensName),
            kCGImagePropertyExifLensSpecification: [Double(focalMM), Double(focalMM), Double(maxAperture), Double(maxAperture)],
            kCGImagePropertyExifFNumber: (Double(fNumber) * 10).rounded() / 10,
            kCGImagePropertyExifApertureValue: 2 * log2(Double(fNumber)),
            kCGImagePropertyExifMaxApertureValue: 2 * log2(Double(maxAperture)),
            kCGImagePropertyExifFocalLength: Double(focalMM),
            kCGImagePropertyExifFocalLenIn35mmFilm: Int(focalMM.rounded()),
            kCGImagePropertyExifISOSpeedRatings: [ratedISO],
            kCGImagePropertyExifSensitivityType: 3,                 // ISO speed: the roll as rated
            kCGImagePropertyExifExposureProgram: 1,                 // manual
            kCGImagePropertyExifMeteringMode: 2,                    // centre-weighted average
            kCGImagePropertyExifFlash: 0,
            kCGImagePropertyExifExposureBiasValue: (Double(exposureStops) * 100).rounded() / 100,
            kCGImagePropertyExifSubjectDistance: (Double(developedM) * 1000).rounded() / 1000,
            kCGImagePropertyExifFileSource: 1,                      // film scanner
            kCGImagePropertyExifCustomRendered: 1,                  // developed and printed
            kCGImagePropertyExifBodySerialNumber: CameraModel.ohiKorS3.serial,
        ]
        if shutterSeconds > 0 {
            exif[kCGImagePropertyExifExposureTime] = Double(en) / Double(ed)
            exif[kCGImagePropertyExifShutterSpeedValue] = -log2(Double(shutterSeconds))
        }
        return [kCGImagePropertyOrientation: 1,                     // developed upright
                kCGImagePropertyExifDictionary: exif,
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: CameraModel.ohiKorS3.make, kCGImagePropertyTIFFModel: CameraModel.ohiKorS3.model,
                                                 kCGImagePropertyTIFFSoftware: software, kCGImagePropertyTIFFDateTime: date,
                                                 kCGImagePropertyTIFFImageDescription: description,
                                                 kCGImagePropertyTIFFOrientation: 1]]
    }

    /// The same, for the DNG's EXIF IFD, as exact fractions.
    var dngTags: [LinearDNG.Tag] {
        typealias T = LinearDNG.Tag
        func rd(_ v: Double, _ den: Int) -> Int { Int((v * Double(den)).rounded()) }
        let date = exifDateText
        var t: [T] = []
        if shutterSeconds > 0 {
            let (n, d) = exposureFraction
            t.append(.rational(33434, [n, d]))                                                  // ExposureTime
            t.append(.srational(37377, [rd(-log2(Double(shutterSeconds)), 1000), 1000]))         // ShutterSpeedValue
        }
        t.append(.rational(33437, [rd(Double(fNumber), 10), 10]))                               // FNumber
        t.append(.short(34850, [1]))                                                            // ExposureProgram: manual
        t.append(.short(34855, [min(max(ratedISO, 1), 65535)]))                                 // ISO
        t.append(.short(34864, [3]))                                                            // SensitivityType: ISO speed
        t.append(.bytes(36864, Array("0232".utf8)))                                             // ExifVersion
        t.append(.ascii(36867, date)); t.append(.ascii(36868, date))                            // DateTimeOriginal / Digitized
        t.append(.rational(37378, [rd(2 * log2(Double(fNumber)), 1000), 1000]))                 // ApertureValue
        t.append(.srational(37380, [rd(Double(exposureStops), 100), 100]))                      // ExposureBiasValue
        t.append(.rational(37381, [rd(2 * log2(Double(maxAperture)), 1000), 1000]))             // MaxApertureValue
        t.append(.rational(37382, [rd(Double(developedM), 1000), 1000]))                        // SubjectDistance
        t.append(.short(37383, [2]))                                                            // MeteringMode: centre-weighted
        t.append(.short(37385, [0]))                                                            // Flash: none
        t.append(.rational(37386, [rd(Double(focalMM), 10), 10]))                               // FocalLength
        t.append(.bytes(37510, Array("ASCII\0\0\0".utf8) + Array(recordText.utf8)))             // UserComment
        t.append(.bytes(41728, [1]))                                                            // FileSource: film scanner
        t.append(.short(41985, [1]))                                                            // CustomRendered
        t.append(.short(41989, [Int(focalMM.rounded())]))                                       // FocalLengthIn35mmFilm
        let f10 = rd(Double(focalMM), 10), a100 = rd(Double(maxAperture), 100)
        t.append(.ascii(42033, CameraModel.ohiKorS3.serial))                                              // BodySerialNumber
        t.append(.rational(42034, [f10, 10, f10, 10, a100, 100, a100, 100]))                    // LensSpecification
        t.append(.ascii(42035, lensMake))                                                       // LensMake
        t.append(.ascii(42036, Self.ascii(lensName)))                                           // LensModel
        return t
    }
}
