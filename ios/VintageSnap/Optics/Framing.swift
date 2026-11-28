import Foundation

// The mounted lens's own field of view on 35 mm's 3:2 (Android Rig.kt `framingFor`).
// The 36 mm side spans the phone sensor's long side; each lens shoots from the
// physical camera whose 35 mm-equivalent focal length is the longest that is
// still no longer than the lens's, and the finder and print crop to the lens.

/// One of the phone's physical back cameras.
struct PhoneCamera: Equatable {
    let id: String              // AVCaptureDevice.uniqueID
    let name: String            // "ultra-wide", "wide", "telephoto"
    /// Focal length that frames the sensor's long side as a 36 mm side would, mm.
    let f36: Float
    /// Pixels on the sensor's long and short side at the capture format used.
    let longPx: Int
    let shortPx: Int
}

struct Framing: Equatable {
    let camera: PhoneCamera
    /// Lens focal / camera's 36 mm-side focal (>= 1).
    let crop: Float

    /// A lens a little wider than any camera, shown at the widest view there is, uncropped,
    /// keeping its own rendering (the 13 mm on a 16 mm ultra-wide): "at the ultra-wide's N mm view".
    func isWider(than lens: Lens) -> Bool { camera.f36 > lens.focalMM * 1.005 }

    /// The camera by its reach, as the bag names it (Android Framing.cameraRole).
    var cameraRole: String { camera.f36 < 20 ? "ultra-wide" : (camera.f36 > 50 ? "tele" : "main") }

    /// The 3:2 frame left after the crop, megapixels.
    var megapixels: Float {
        let w = Float(camera.longPx) / crop
        let h = min(w * 2 / 3, Float(camera.shortPx) / crop)
        return w * h / 1e6
    }
}

/// Lenses whose crop leaves less than this are hidden from the bag.
let minimumFramingMegapixels: Float = 1

/// The camera and crop a lens shoots with, or nil when no camera on this phone can frame it.
func framingFor(_ lens: Lens, cameras: [PhoneCamera]) -> Framing? {
    if lens.projection != .rectilinear { return nil }
    let usable = cameras.sorted { $0.f36 < $1.f36 }
    guard let cam = usable.last(where: { $0.f36 <= lens.focalMM * 1.005 }) else {
        // A lens a little wider than any camera (up to 1.35x) is framed on the widest at crop 1.
        guard let widest = usable.first, widest.f36 <= lens.focalMM * 1.35 else { return nil }
        return Framing(camera: widest, crop: 1)
    }
    let fr = Framing(camera: cam, crop: lens.focalMM / cam.f36)
    return fr.megapixels >= minimumFramingMegapixels ? fr : nil
}
