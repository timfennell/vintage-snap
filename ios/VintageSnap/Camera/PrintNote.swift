import Foundation
import ImageIO

/// What the light table needs to know about a print, written into the print itself (Android
/// 0.1.9): JSON in its EXIF UserComment, so the gallery's copy carries its roll, frame, stock and
/// label wherever it goes. EXIF text is ASCII, so anything else is written \u-escaped (which JSON
/// reads back as it was).
struct PrintNote: Codable {
    var roll: Int
    var frame: Int
    var stock: String
    var label: String
    var bw: Bool = false
    /// The roll's rating, pushed (+) or pulled (-) (Android 0.1.20: the film shelf's samples).
    var push: Int? = nil

    /// The note as EXIF-safe JSON text.
    var exifText: String {
        guard let d = try? JSONEncoder().encode(self), let s = String(data: d, encoding: .utf8) else { return "" }
        return s.unicodeScalars.map { $0.value >= 32 && $0.value <= 126 ? String($0) : String(format: "\\u%04x", $0.value) }.joined()
    }

    static func from(exifText s: String) -> PrintNote? {
        guard let d = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PrintNote.self, from: d)
    }

    /// EXIF's own date form.
    static let exifDate: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"; return f
    }()

    /// The JPEG's properties carrying the note and the time it was taken.
    func properties(taken: Date, lens: String) -> [CFString: Any] {
        [kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: exifText,
                                          kCGImagePropertyExifDateTimeOriginal: Self.exifDate.string(from: taken)],
         kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Vintage Snap", kCGImagePropertyTIFFModel: lens,
                                          kCGImagePropertyTIFFSoftware: "Vintage Snap"]]
    }

    /// The note and the time taken, read from an image's properties.
    static func read(_ props: [CFString: Any]) -> (note: PrintNote?, taken: Date?) {
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let note = (exif?[kCGImagePropertyExifUserComment] as? String).flatMap(from(exifText:))
        let taken = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap(exifDate.date(from:))
        return (note, taken)
    }
}

extension Array where Element == PrintEntry {
    /// Prints from before their roll was noted in them: rolls pieced back together from the order
    /// they were made in (a new roll where the stock changes or the count starts over), numbered
    /// below zero so they never meet a real roll.
    mutating func pieceTogetherRolls() {
        var pseudo = 0, lastFrame = Int.max, lastStock = ""
        for i in indices.filter({ self[$0].roll == 0 }).sorted(by: { self[$0].taken < self[$1].taken }) {
            if pseudo == 0 || self[i].frame <= lastFrame || self[i].stock != lastStock { pseudo += 1 }
            self[i].roll = -pseudo; lastFrame = self[i].frame; lastStock = self[i].stock
        }
    }
}
