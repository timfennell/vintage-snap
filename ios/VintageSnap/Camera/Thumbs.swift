import Combine
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
#if !targetEnvironment(macCatalyst)
import Photos
import UIKit
#endif

/// A thumbnail's level of detail, picked by how big a frame is on the screen (Android a6200cb Thumbs):
///  - small  (384 px long side): the table at its usual zoom, the film shelf, the camera's corner
///  - medium (1024 px): the loupe, the print view while the print loads
///  - large  (2048 px): the loupe at its strongest, a frame or two on screen
enum ThumbLevel: Int, CaseIterable {
    case small, medium, large
    var px: Int { [384, 1024, 2048][rawValue] }

    /// The level a frame `px` (device pixels) tall on the screen wants.
    static func forPixels(_ px: CGFloat) -> ThumbLevel {
        px <= CGFloat(ThumbLevel.small.px) * 1.15 ? .small : (px <= CGFloat(ThumbLevel.medium.px) * 1.15 ? .medium : .large)
    }
}

/// Ticks when thumbnails arrive: views that draw them observe it, to be drawn again then.
@MainActor
final class ThumbTick: ObservableObject {
    static let shared = ThumbTick()
    @Published private(set) var version = 0
    fileprivate func bump() { version &+= 1 }
}

/// The light table's thumbnails, kept by the app so a print is never read again from Photos once
/// it's been seen: small JPEGs in Caches/thumbs, one per print and level of detail, named by the
/// print's key (its Photos asset, or its file in the app). Only what's asked for is made, off the
/// main thread, newest request first (the frames on screen before the ones panned past); a
/// request not asked for again within 4 s is dropped. In memory, an LRU by bytes holds them.
final class Thumbs: @unchecked Sendable {
    static let shared = Thumbs()

    /// Where a print's picture is read from when no thumbnail of it has been made yet.
    enum Source { case asset(String), file(URL) }

    private let dir: URL
    private let lock = NSLock()
    private struct Item { let img: CGImage; let cost: Int; var used: UInt64 }
    private var mem: [String: Item] = [:]               // "<key>_<level>"
    private var memBytes = [0, 0]                         // small, medium+large
    private let memCap: [Int]
    private var useClock: UInt64 = 0
    private var queue: [String] = []                      // "<key>_<level>", newest last
    private var wanted: [String: Date] = [:]
    private var sources: [String: Source] = [:]           // by key
    private var failed = Set<String>()
    private var workers = 0
    private var tickPosted = false

    private init() {
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Android: maxMemory/10 for the small ones, /7 shared by medium and large; here a share of the
        // phone's memory (a 4 GB iPhone: ~100 and ~140 MB)
        let ram = Int(min(ProcessInfo.processInfo.physicalMemory, 16 << 30))
        memCap = [ram / 40, ram / 28]
    }

    private func slot(_ l: ThumbLevel) -> Int { l == .small ? 0 : 1 }
    private func name(_ key: String, _ l: ThumbLevel) -> String { "\(key)_\(l.rawValue)" }
    private func file(_ key: String, _ l: ThumbLevel) -> URL { dir.appendingPathComponent(name(key, l) + ".jpg") }

    /// A key safe as a file name.
    static func key(asset id: String) -> String { "a-" + id.replacingOccurrences(of: "/", with: "~") }
    static func key(file u: URL) -> String {
        let mt = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
        return "f-" + u.deletingPathExtension().lastPathComponent + "-\(Int(mt))"
    }

    private func cached(_ n: String) -> CGImage? {
        guard var it = mem[n] else { return nil }
        useClock += 1; it.used = useClock; mem[n] = it
        return it.img
    }
    private func put(_ n: String, _ level: ThumbLevel, _ img: CGImage) {
        let s = slot(level), cost = img.bytesPerRow * img.height
        if let old = mem[n] { memBytes[s] -= old.cost }
        useClock += 1
        mem[n] = Item(img: img, cost: cost, used: useClock)
        memBytes[s] += cost
        while memBytes[s] > memCap[s] {
            let inSlot = mem.filter { slot(ThumbLevel(rawValue: Int(String($0.key.last!))!) ?? .small) == s && $0.key != n }
            guard let lru = inSlot.min(by: { $0.value.used < $1.value.used }) else { break }
            memBytes[s] -= lru.value.cost; mem[lru.key] = nil
        }
    }

    /// The best thumbnail at hand for the print `key` at `level`: that level if it's loaded, else
    /// the nearest other one loaded (lower first), else nil. Asks for `level` if it isn't loaded.
    func get(_ key: String, _ src: Source, _ level: ThumbLevel) -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        if let i = cached(name(key, level)) { return i }
        request(key, src, level)
        for l in ThumbLevel.allCases.reversed() where l.rawValue < level.rawValue { if let i = cached(name(key, l)) { return i } }
        for l in ThumbLevel.allCases where l.rawValue > level.rawValue { if let i = cached(name(key, l)) { return i } }
        return nil
    }

    /// A print just developed (or just read from Photos): its small and medium thumbnails made
    /// now from the picture in hand. Returns the medium one (what the app holds of it this session).
    @discardableResult
    func seed(_ key: String, _ picture: CGImage) -> CGImage? {
        var medium: CGImage?
        for l in [ThumbLevel.small, .medium] {
            guard let t = Self.fit(picture, l.px) else { continue }
            write(t, file(key, l))
            lock.lock(); put(name(key, l), l, t); lock.unlock()
            if l == .medium { medium = t }
        }
        tick()
        return medium
    }

    /// A print gone from Photos (or changed there): its thumbnails go too.
    func forget(_ key: String) {
        lock.lock()
        for l in ThumbLevel.allCases {
            let n = name(key, l)
            if let it = mem.removeValue(forKey: n) { memBytes[slot(l)] -= it.cost }
            wanted[n] = nil; failed.remove(n)
        }
        lock.unlock()
        for l in ThumbLevel.allCases { try? FileManager.default.removeItem(at: file(key, l)) }
    }

    /// Thumbnail files of prints no longer on the table (`keep`: the keys that are).
    func prune(keep: Set<String>) {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var gone = Set<String>()
        for f in files {
            guard let us = f.range(of: "_", options: .backwards) else { continue }
            let k = String(f[..<us.lowerBound])
            if !keep.contains(k) { gone.insert(k) }
        }
        for k in gone { forget(k) }
        if !gone.isEmpty { print("[thumbs] \(gone.count) prints' thumbnails released") }
    }

    // lock held
    private func request(_ key: String, _ src: Source, _ level: ThumbLevel) {
        let n = name(key, level)
        if failed.contains(n) { return }
        if wanted[n] != nil, let i = queue.lastIndex(of: n) { queue.remove(at: i) }   // asked again: to the front
        wanted[n] = Date()
        queue.append(n)
        sources[key] = src
        if workers < 2 {
            workers += 1
            DispatchQueue.global(qos: .utility).async { self.work() }
        }
    }

    private func work() {
        while true {
            var job: (String, String, ThumbLevel, Source)?
            lock.lock()
            // the newest request first; ones not asked for again lately are dropped
            let now = Date()
            while let n = queue.popLast() {
                let us = n.range(of: "_", options: .backwards)!
                let key = String(n[..<us.lowerBound]), level = ThumbLevel(rawValue: Int(n[us.upperBound...]) ?? 0) ?? .small
                if let s = sources[key], let t = wanted[n], now.timeIntervalSince(t) < 4 { job = (n, key, level, s); break }
                wanted[n] = nil
            }
            if job == nil { workers -= 1 }
            lock.unlock()
            guard let (n, key, level, src) = job else { return }
            let img = autoreleasepool { load(key, level, src) }
            if img == nil { print("[thumbs] \(n): nothing made") }
            lock.lock()
            wanted[n] = nil
            if let i = img { put(n, level, i) } else { failed.insert(n) }
            lock.unlock()
            if img != nil { tick() }
        }
    }

    /// From its file if made before, else made now from a bigger one or the print itself, and kept.
    private func load(_ key: String, _ level: ThumbLevel, _ src: Source) -> CGImage? {
        let f = file(key, level)
        if let i = Self.read(f) { return i }
        // a bigger thumbnail already made shrinks faster than the print is read
        for l in ThumbLevel.allCases where l.rawValue > level.rawValue {
            lock.lock(); let c = cached(name(key, l)); lock.unlock()
            if let up = c ?? Self.read(file(key, l)), let t = Self.fit(up, level.px) { write(t, f); return t }
        }
        var img: CGImage?
        switch src {
        case .file(let u):
            if let s = CGImageSourceCreateWithURL(u as CFURL, nil) {
                img = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                 kCGImageSourceCreateThumbnailWithTransform: true,
                                                                 kCGImageSourceThumbnailMaxPixelSize: level.px] as CFDictionary)
            }
        case .asset(let id):
            #if !targetEnvironment(macCatalyst)
            img = Self.fromPhotos(id, level.px)
            #endif
        }
        if let i = img { write(i, f) }
        return img
    }

    #if !targetEnvironment(macCatalyst)
    /// Photos' own resizing of the asset (fast: it keeps its own smaller copies).
    private static func fromPhotos(_ id: String, _ px: Int) -> CGImage? {
        guard let a = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let o = PHImageRequestOptions()
        o.isSynchronous = true; o.isNetworkAccessAllowed = true; o.deliveryMode = .highQualityFormat; o.resizeMode = .exact
        let s = CGFloat(px) / CGFloat(max(a.pixelWidth, a.pixelHeight, 1))
        let size = s < 1 ? CGSize(width: (CGFloat(a.pixelWidth) * s).rounded(), height: (CGFloat(a.pixelHeight) * s).rounded())
                         : CGSize(width: a.pixelWidth, height: a.pixelHeight)
        var out: CGImage?
        PHImageManager.default().requestImage(for: a, targetSize: size, contentMode: .aspectFit, options: o) { im, _ in out = im?.cgImage }
        return out
    }
    #endif

    private static func read(_ u: URL) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(s, 0, nil)
    }

    /// The picture no bigger than `long` px on its long side.
    static func fit(_ img: CGImage, _ long: Int) -> CGImage? {
        let s = CGFloat(long) / CGFloat(max(img.width, img.height))
        if s >= 1 { return img }
        let w = max(1, Int(CGFloat(img.width) * s)), h = max(1, Int(CGFloat(img.height) * s))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// As a JPEG (quality 90), to a .part file and then renamed.
    private func write(_ img: CGImage, _ u: URL) {
        let tmp = u.appendingPathExtension("part")
        guard let d = CGImageDestinationCreateWithURL(tmp as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        if CGImageDestinationFinalize(d) {
            try? FileManager.default.removeItem(at: u)
            try? FileManager.default.moveItem(at: tmp, to: u)
        } else { try? FileManager.default.removeItem(at: tmp) }
    }

    /// One tick for a burst of arrivals (a redraw per ~1/30 s at most).
    private func tick() {
        lock.lock()
        if tickPosted { lock.unlock(); return }
        tickPosted = true
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.033) {
            self.lock.lock(); self.tickPosted = false; self.lock.unlock()
            MainActor.assumeIsolated { ThumbTick.shared.bump() }
        }
    }
}

extension PrintEntry {
    /// Where the thumbnails are kept: by its Photos asset, else by its file in the app; nil for the
    /// frame in the darkroom.
    var thumbKey: String? {
        assetID.map(Thumbs.key(asset:)) ?? fileKey
    }
    /// Its picture at a level of detail: the one held in hand (prints developed this session), or
    /// the cache's when it has one that fine (asked for if it hasn't).
    func thumb(_ level: ThumbLevel) -> CGImage? {
        guard let key = thumbKey else { return own }
        if let o = own, level == .small { return o }
        let src: Thumbs.Source = assetID.map { .asset($0) } ?? .file(url)
        return Thumbs.shared.get(key, src, level) ?? own
    }
    /// Its picture, small.
    var preview: CGImage? { thumb(.small) }
}
