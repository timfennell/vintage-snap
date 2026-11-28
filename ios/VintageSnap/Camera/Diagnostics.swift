import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// A running report for beta testers (the LiDAR tester first): what the phone has, how each frame
/// was taken (LiDAR depth or not, its size and distances), how the developer put the depth to
/// scale, and timings. Written to Documents/Diagnostics (log.txt, plus each frame's LiDAR depth),
/// which the Files app shows under On My iPhone › Vintage Snap, so a tester can send the folder.
enum Diagnostics {
    private static let queue = DispatchQueue(label: "app.vintagesnap.diagnostics")
    nonisolated(unsafe) private static var started = false

    static var folder: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Diagnostics")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// The phone's model id (e.g. iPhone16,1) and system.
    static var device: String {
        var u = utsname(); uname(&u)
        let model = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        #if canImport(UIKit)
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        #else
        let os = ""
        #endif
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        return "\(model) · \(os) · Vintage Snap \(v)"
    }

    /// A line in the log (and the console), time-stamped.
    static func note(_ line: String) {
        print("[diag] " + line)
        queue.async {
            let f = folder.appendingPathComponent("log.txt")
            var text = ""
            if !started { started = true; text += "\n==== \(Date()) · \(device)\n" }
            text += "\(stamp()) \(line)\n"
            if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
            else { try? Data(text.utf8).write(to: f) }
        }
    }

    /// Keeps a copy of a frame's small LiDAR files (the app clears its negatives once a print is in Photos).
    static func keep(_ files: [URL]) {
        queue.async {
            for u in files where FileManager.default.fileExists(atPath: u.path) {
                let to = folder.appendingPathComponent(u.lastPathComponent)
                try? FileManager.default.removeItem(at: to)
                try? FileManager.default.copyItem(at: u, to: to)
            }
        }
    }

    private static func stamp() -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f.string(from: Date())
    }
}
