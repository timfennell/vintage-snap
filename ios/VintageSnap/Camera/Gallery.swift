#if !targetEnvironment(macCatalyst)
import Foundation
import ImageIO
import Photos

/// The prints' home on the phone (Android 0.1.9's Pictures/Vintage Snap): a "Vintage Snap" album
/// in Photos. Each print goes in as one asset, its JPEG with the HDR DNG paired as the RAW; the
/// camera's own DNG, when the RAW switch is on, as an asset of its own (`<print>_RAW.dng`).
/// The light table reads the album itself, so a print deleted in Photos leaves the table.
enum Gallery {
    static let albumName = "Vintage Snap"

    static func authorized() async -> Bool {
        let s = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return s == .authorized || s == .limited
    }

    /// The album, made the first time.
    static func album() async throws -> PHAssetCollection {
        if let a = find() { return a }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumName)
        }
        guard let a = find() else { throw NSError(domain: "Gallery", code: 1, userInfo: [NSLocalizedDescriptionKey: "no album"]) }
        return a
    }
    private static func find() -> PHAssetCollection? {
        let o = PHFetchOptions(); o.predicate = NSPredicate(format: "title = %@", albumName)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: o).firstObject
    }

    /// Saves a print (and its DNG) into the album; the asset's id, or throws (the app then keeps its copies).
    static func save(print jpg: URL, dng: URL?, cameraRaw: URL?) async throws -> String {
        guard await authorized() else { throw NSError(domain: "Gallery", code: 2, userInfo: [NSLocalizedDescriptionKey: "Photos access is off"]) }
        let album = try await album()
        var id: String?
        try await PHPhotoLibrary.shared().performChanges {
            func opts(_ name: String) -> PHAssetResourceCreationOptions { let o = PHAssetResourceCreationOptions(); o.originalFilename = name; return o }
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .photo, fileURL: jpg, options: opts(jpg.lastPathComponent))
            if let d = dng { req.addResource(with: .alternatePhoto, fileURL: d, options: opts(d.lastPathComponent)) }
            req.creationDate = Date()
            var placeholders = [req.placeholderForCreatedAsset].compactMap { $0 }
            id = req.placeholderForCreatedAsset?.localIdentifier
            if let raw = cameraRaw {
                let r = PHAssetCreationRequest.forAsset()
                r.addResource(with: .photo, fileURL: raw, options: opts(jpg.deletingPathExtension().lastPathComponent + "_RAW.dng"))
                placeholders += [r.placeholderForCreatedAsset].compactMap { $0 }
            }
            PHAssetCollectionChangeRequest(for: album)?.addAssets(placeholders as NSArray)
        }
        guard let got = id else { throw NSError(domain: "Gallery", code: 3) }
        return got
    }

    /// The light table's index (Android a6200cb lighttable.json): what each print in the album is
    /// (its note, read from its EXIF once), by asset id, with the date Photos last changed it, or a
    /// skip for assets that aren't prints. Opening the table then reads no print at all, only the album's list.
    struct Indexed: Codable {
        var mod: Double
        var skip: Bool? = nil
        var name: String? = nil
        var note: PrintNote? = nil
        var taken: Double? = nil
    }
    private static var indexURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("lighttable.json")
    }
    private static func loadIndex() -> [String: Indexed] {
        guard let d = try? Data(contentsOf: indexURL) else { return [:] }
        do { return try JSONDecoder().decode([String: Indexed].self, from: d) } catch { print("[gallery] light table index unreadable: \(error)"); return [:] }
    }
    private static func saveIndex(_ m: [String: Indexed]) {
        guard let d = try? JSONEncoder().encode(m) else { return }
        let tmp = indexURL.appendingPathExtension("part")
        do { try d.write(to: tmp); _ = try FileManager.default.replaceItemAt(indexURL, withItemAt: tmp) }
        catch { try? FileManager.default.moveItem(at: tmp, to: indexURL) }
    }

    /// The prints in the album (VINTAGESNAP_*, not the cameras' RAWs), oldest first, without their
    /// pictures (the thumbnail cache has those); and the album's asset ids, or nil if it couldn't be
    /// read (then nothing is taken off the table).
    static func prints() async -> (prints: [PrintEntry], ids: Set<String>?) {
        let s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard s == .authorized || s == .limited else { return ([], nil) }
        guard let album = find() else { return ([], []) }
        let o = PHFetchOptions(); o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let assets = PHAsset.fetchAssets(in: album, options: o)
        var list: [PHAsset] = []
        assets.enumerateObjects { a, _, _ in list.append(a) }
        var index = loadIndex(), changed = false, read = 0
        let ids = Set(list.map(\.localIdentifier))
        let before = index.count
        index = index.filter { ids.contains($0.key) }                    // deleted from the album
        if index.count != before { changed = true }
        var out: [PrintEntry] = []
        for a in list {
            let mod = (a.modificationDate ?? a.creationDate ?? .distantPast).timeIntervalSince1970
            var e = index[a.localIdentifier]
            if e == nil || e!.mod != mod {
                // new, or changed in Photos: read once (its thumbnails made while the picture's in hand)
                if e != nil { Thumbs.shared.forget(Thumbs.key(asset: a.localIdentifier)) }
                guard let fresh = await readOne(a, mod) else { continue }     // not readable now (offline?): next time
                e = fresh; index[a.localIdentifier] = fresh; changed = true; read += 1
            }
            guard let x = e, x.skip != true, let name = x.name else { continue }
            let n = x.note
            out.append(PrintEntry(roll: n?.roll ?? 0, frame: n?.frame ?? 0, label: n?.label ?? name,
                                  url: URL(fileURLWithPath: "/photos").appendingPathComponent(name), stock: n?.stock ?? "", bw: n?.bw ?? false,
                                  taken: x.taken.map { Date(timeIntervalSince1970: $0) } ?? a.creationDate ?? Date(),
                                  assetID: a.localIdentifier, push: n?.push))
        }
        if changed { saveIndex(index) }
        print("[gallery] light table: \(out.count) prints in the album (\(read) read from their files)")
        return (out, ids)
    }

    /// One asset's entry: its note from the print's EXIF, or a skip.
    private static func readOne(_ a: PHAsset, _ mod: Double) async -> Indexed? {
        let res = PHAssetResource.assetResources(for: a)
        guard let main = res.first(where: { $0.type == .photo }), main.originalFilename.hasPrefix("VINTAGESNAP_"),
              !main.originalFilename.hasSuffix("_RAW.dng") else { return Indexed(mod: mod, skip: true) }
        guard let data = await imageData(a), let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        let (note, taken) = PrintNote.read(props)
        if let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                  kCGImageSourceCreateThumbnailWithTransform: true,
                                                                  kCGImageSourceThumbnailMaxPixelSize: ThumbLevel.medium.px] as CFDictionary) {
            Thumbs.shared.seed(Thumbs.key(asset: a.localIdentifier), img)
        }
        return Indexed(mod: mod, name: main.originalFilename, note: note, taken: taken?.timeIntervalSince1970)
    }

    /// The print at up to `px` on its long side, from Photos (the print view, while it's open).
    static func image(_ assetID: String, px: Int) async -> CGImage? {
        guard let a = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else { return nil }
        return await withCheckedContinuation { c in
            let o = PHImageRequestOptions(); o.isNetworkAccessAllowed = true; o.deliveryMode = .highQualityFormat; o.resizeMode = .exact
            let s = min(1, CGFloat(px) / CGFloat(max(a.pixelWidth, a.pixelHeight, 1)))
            let size = CGSize(width: (CGFloat(a.pixelWidth) * s).rounded(), height: (CGFloat(a.pixelHeight) * s).rounded())
            PHImageManager.default().requestImage(for: a, targetSize: size, contentMode: .aspectFit, options: o) { im, _ in c.resume(returning: im?.cgImage) }
        }
    }

    private static func imageData(_ a: PHAsset) async -> Data? {
        await withCheckedContinuation { c in
            let o = PHImageRequestOptions(); o.isNetworkAccessAllowed = true; o.deliveryMode = .highQualityFormat; o.version = .original
            PHImageManager.default().requestImageDataAndOrientation(for: a, options: o) { d, _, _, _ in c.resume(returning: d) }
        }
    }

    /// The print's files out of Photos into a temporary folder, for sharing: the JPEG and its DNG.
    static func export(_ assetID: String) async -> (jpg: URL?, dng: URL?) {
        guard let a = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else { return (nil, nil) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("share", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var jpg: URL?, dng: URL?
        for r in PHAssetResource.assetResources(for: a) where r.type == .photo || r.type == .alternatePhoto {
            let u = dir.appendingPathComponent(r.originalFilename)
            try? FileManager.default.removeItem(at: u)
            let o = PHAssetResourceRequestOptions(); o.isNetworkAccessAllowed = true
            let ok: Bool = await withCheckedContinuation { c in
                PHAssetResourceManager.default().writeData(for: r, toFile: u, options: o) { err in c.resume(returning: err == nil) }
            }
            if ok { if r.type == .photo { jpg = u } else { dng = u } }
        }
        return (jpg, dng)
    }
}

/// Photos told of a change (Android's MediaStore ContentObserver): a print deleted in Photos while
/// the app is open leaves the table. A burst of changes (a print and its DNG) is read once, 0.8 s
/// after; not while a frame develops (its print lands in the album before the frame knows its asset).
final class GalleryWatch: NSObject, PHPhotoLibraryChangeObserver {
    private let refresh: @MainActor () -> Void
    private let developing: @MainActor () -> Bool
    private var pending: DispatchWorkItem?
    private var registered = false

    init(developing: @escaping @MainActor () -> Bool, refresh: @escaping @MainActor () -> Void) {
        self.developing = developing; self.refresh = refresh
        super.init()
    }
    /// Once Photos access is given (never asks for it itself).
    func start() {
        let s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard !registered, s == .authorized || s == .limited else { return }
        registered = true
        PHPhotoLibrary.shared().register(self)
    }
    deinit { if registered { PHPhotoLibrary.shared().unregisterChangeObserver(self) } }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        DispatchQueue.main.async { self.later(0.8) }
    }
    private func later(_ s: Double) {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                if self.developing() { self.later(2) } else { self.refresh() }
            }
        }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }
}
#endif
