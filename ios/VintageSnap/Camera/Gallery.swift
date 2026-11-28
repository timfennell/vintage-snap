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

    /// Prints read once, by asset id: the album is read again often, the pictures needn't be.
    nonisolated(unsafe) private static var cache: [String: PrintEntry] = [:]

    /// The prints in the album (VINTAGESNAP_*, not the cameras' RAWs), oldest first.
    static func prints() async -> [PrintEntry] {
        let s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard s == .authorized || s == .limited, let album = find() else { return [] }
        let o = PHFetchOptions(); o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let assets = PHAsset.fetchAssets(in: album, options: o)
        var out: [PrintEntry] = []
        var list: [PHAsset] = []
        assets.enumerateObjects { a, _, _ in list.append(a) }
        for a in list {
            if let c = cache[a.localIdentifier] { out.append(c); continue }
            let res = PHAssetResource.assetResources(for: a)
            guard let main = res.first(where: { $0.type == .photo }), main.originalFilename.hasPrefix("VINTAGESNAP_"),
                  !main.originalFilename.hasSuffix("_RAW.dng") else { continue }
            guard let data = await imageData(a), let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                                                         kCGImageSourceThumbnailMaxPixelSize: 1400] as CFDictionary) else { continue }
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
            let (note, taken) = PrintNote.read(props)
            let name = main.originalFilename
            let e = PrintEntry(roll: note?.roll ?? 0, frame: note?.frame ?? 0, label: note?.label ?? name, image: img,
                               url: URL(fileURLWithPath: "/photos").appendingPathComponent(name), stock: note?.stock ?? "", bw: note?.bw ?? false,
                               taken: taken ?? a.creationDate ?? Date(), assetID: a.localIdentifier, push: note?.push)
            cache[a.localIdentifier] = e
            out.append(e)
        }
        return out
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
#endif
