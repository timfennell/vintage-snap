import SwiftUI

/// A lens maker's ring (Android 0.1.18 RingStyle), by the first word of the lens's name: the
/// barrel's finish (0 glossy black enamel, 1 satin silver, 2 antique brass, 3 matte black plastic,
/// 4 zebra), the metal under the enamel, the knurl (1 pyramid studs, 2 straight ribs, 3 rounded
/// scallops, 4 diamond, 5 moulded ribs), the figures' typeface and ink, engraved or printed, and
/// the maker's accent (infinity, the slow speeds, the widest stop).
struct RingStyle: Equatable {
    var finish: Int
    var under: SIMD3<Float>
    var knurl: Int
    var typeface: String
    var ink: Color
    var engraved = true
    var accent = Color(hex: 0xE8803A)

    static let brassUnder = SIMD3<Float>(0xC9, 0xA0, 0x4E) / 255
    static let aluUnder = SIMD3<Float>(0xB9, 0xBE, 0xC4) / 255
    static let whiteInk = Color(hex: 0xEDE8DE), blackInk = Color(hex: 0x141414)

    static func of(_ lensName: String) -> RingStyle {
        switch lensName.split(separator: " ").first.map(String.init) ?? "" {
        case "Itabashi": return RingStyle(finish: 0, under: aluUnder, knurl: 3, typeface: "sans-serif-medium", ink: whiteInk, accent: Color(hex: 0xE9C04A))
        case "Lahntal": return RingStyle(finish: 1, under: aluUnder, knurl: 2, typeface: "sans-serif-condensed", ink: blackInk, accent: Color(hex: 0xC0281E))
        case "Kwanon": return RingStyle(finish: 1, under: aluUnder, knurl: 4, typeface: "sans-serif", ink: blackInk, accent: Color(hex: 0x2A7A3A))
        case "Vienna": return RingStyle(finish: 2, under: brassUnder, knurl: 4, typeface: "serif", ink: blackInk, accent: Color(hex: 0x6A1E14))
        case "Munich": return RingStyle(finish: 0, under: brassUnder, knurl: 2, typeface: "serif", ink: whiteInk, accent: Color(hex: 0xD9B35A))
        case "Jena": return RingStyle(finish: 4, under: aluUnder, knurl: 3, typeface: "sans-serif", ink: whiteInk, accent: Color(hex: 0xD8312A))
        case "Krasnogorsk": return RingStyle(finish: 0, under: aluUnder, knurl: 4, typeface: "sans-serif-condensed", ink: whiteInk, accent: Color(hex: 0xE04436))
        case "Görlitz": return RingStyle(finish: 1, under: aluUnder, knurl: 3, typeface: "sans-serif", ink: blackInk, accent: Color(hex: 0x1F5FA8))
        case "Leningrad", "Kowloon", "Burnside":
            return RingStyle(finish: 3, under: aluUnder, knurl: 5, typeface: "sans-serif-black", ink: whiteInk, engraved: false, accent: Color(hex: 0xF2D23C))
        default: return RingStyle(finish: 0, under: brassUnder, knurl: 1, typeface: "sans-serif", ink: whiteInk)   // Ohi and the rest
        }
    }
}
