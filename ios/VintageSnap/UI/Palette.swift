import SwiftUI

/// The body's colours (Android ui/Theme.kt Palette).
enum Palette {
    static let leather = Color(hex: 0x070706)
    static let panel = Color(hex: 0x0F0E0D)
    static let panelHi = Color(hex: 0x181716)
    static let amber = Color(hex: 0xE8B04A)
    static let cream = Color(hex: 0xEDE3D0)
    static let dim = Color(hex: 0x9A9080)
    static let led = Color(hex: 0xFF3B24)
    static let chromeHi = Color(hex: 0xE6E6E2)
    static let chromeLo = Color(hex: 0x7C7C78)
    static let engraving = Color(hex: 0xF2EEE6)
    static let orange = Color(hex: 0xFF8A2A)     // the DoF scale and the index on the barrel
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255, opacity: alpha)
    }
}
