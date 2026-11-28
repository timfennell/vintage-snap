import CoreText
import SwiftUI

@main
struct VintageSnapApp: App {
    init() {
        setvbuf(stdout, nil, _IOLBF, 0)          // log lines as they happen (tests read them)
        Fonts.register()
    }

    var body: some Scene {
        WindowGroup {
            BodyView()
                .preferredColorScheme(.dark)
                .statusBarHidden()
        }
    }
}

/// Jost (OFL), standing in for Futura as on Android and in Vintage Click.
enum Fonts {
    static func register() {
        guard let url = Bundle.main.url(forResource: "Jost", withExtension: "ttf") else { return }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }

    static func jost(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom("Jost", size: size).weight(weight)
    }
}
