import AVFoundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The camera's sounds and haptics (Android ui/Sounds.kt, Haptics.kt): Vintage Click's
/// recordings of a real Nikon, a random take each time, never the same twice running, a
/// touch faster or slower and louder or softer; detents tick, the shutter clunks.
@MainActor
final class Feel {
    static let shared = Feel()

    enum Event: CaseIterable {
        case shutter, advance, aperture, lens, film, dial
        var prefix: String {
            switch self {
            case .shutter: return "shutter-"; case .advance: return "film-advance-"; case .aperture: return "iris-click"
            case .lens: return "lens-change-"; case .film: return "film-change-"; case .dial: return "shutter-change-"
            }
        }
    }

    private var takes: [Event: [URL]] = [:]
    private var last: [Event: Int] = [:]
    private var players: [AVAudioPlayer] = []
    /// The whole-release recordings by the speed they were taken at (seconds).
    private var releases: [(Float, URL)] = []
    #if canImport(UIKit) && !targetEnvironment(macCatalyst)
    private let tickGen = UIImpactFeedbackGenerator(style: .light)
    private let clickGen = UIImpactFeedbackGenerator(style: .rigid)
    private let clunkGen = UIImpactFeedbackGenerator(style: .heavy)
    #endif

    private init() {
        let all = (Bundle.main.urls(forResourcesWithExtension: "m4a", subdirectory: nil) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
        for e in Event.allCases {
            takes[e] = all.filter { u in
                let n = u.deletingPathExtension().lastPathComponent
                if e == .aperture { return n == "iris-click" }
                guard n.hasPrefix(e.prefix) else { return false }
                // "shutter-30" is a take of the shutter; "shutter-0.125" (slow) and "shutter-change" are not.
                return Int(n.dropFirst(e.prefix.count)) != nil
            }
        }
        // Game audio on the media volume, loud (Android 0.1.4: sonification was barely audible),
        // mixed with whatever else is playing.
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        releases = all.compactMap { u in
            let n = u.deletingPathExtension().lastPathComponent
            // VC Sounds.speed: "125" -> 1/125 s, "8" -> 1/8 s; "1" and decimals are seconds ("0.5": half a second)
            let token = String(n.dropFirst(8))
            guard n.hasPrefix("shutter-"), let d = Float(token), d > 0 else { return nil }
            return (token.contains(".") || d <= 1 ? d : 1 / d, u)
        }
    }

    /// Plays a take; returns its length as it plays, ms (Android 0.1.22: the film's loading time).
    @discardableResult
    func play(_ e: Event, volume: Float = 1) -> Double {
        guard let list = takes[e], !list.isEmpty else { return 0 }
        var i = Int.random(in: 0..<list.count)
        if list.count > 1 && i == last[e] { i = (i + 1) % list.count }
        last[e] = i
        guard let p = try? AVAudioPlayer(contentsOf: list[i]) else { return 0 }
        p.volume = volume * Float.random(in: 0.85...1)
        p.enableRate = true; p.rate = Float.random(in: 0.96...1.04)
        p.play()
        players.removeAll { !$0.isPlaying }
        players.append(p)
        return p.duration / Double(p.rate) * 1000
    }

    /// The shutter at its speed (VC Sounds.fire): the release recorded nearest in stops, at rate
    /// 1, since its length is the speed.
    func fire(shutterSeconds t: Float, volume: Float = 1) {
        guard let best = releases.min(by: { abs(log2($0.0 / t)) < abs(log2($1.0 / t)) }),
              let p = try? AVAudioPlayer(contentsOf: best.1) else { play(.shutter, volume: volume); return }
        p.volume = volume
        p.play()
        players.removeAll { !$0.isPlaying }
        players.append(p)
    }

    func tick() {
        #if canImport(UIKit) && !targetEnvironment(macCatalyst)
        tickGen.impactOccurred(intensity: 0.5)
        #endif
    }
    func click() {
        #if canImport(UIKit) && !targetEnvironment(macCatalyst)
        clickGen.impactOccurred()
        #endif
    }
    func clunk() {
        #if canImport(UIKit) && !targetEnvironment(macCatalyst)
        clunkGen.impactOccurred()
        #endif
    }
}
