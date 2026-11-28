import CoreImage
import CoreVideo
import Foundation

/// An 8-bit sRGB picture in memory (RGBA, row 0 at the top), for the depth networks' input.
/// The networks are sensitive to how the photo is shrunk for them: Android's
/// `Bitmap.createScaledBitmap(..., filter = true)` is a plain bilinear resize sampled at pixel
/// centres, with no pre-blur, and Metric3D's scale moves by several per cent with anything
/// else (Core Image's downscale averages over areas). So both apps resize the same way, here.
struct Picture8 {
    let width: Int, height: Int
    var rgba: [UInt8]

    /// Decode an image file upright (its EXIF orientation applied), as Android's decodeUpright.
    /// `upright: false` keeps the pixels as stored (ARKit's frames, in the sensor's orientation).
    static func load(_ url: URL, upright: Bool = true) -> Picture8? {
        guard let img = CIImage(contentsOf: url, options: [.applyOrientationProperty: upright]) else { return nil }
        let e = img.extent.integral
        let w = Int(e.width), h = Int(e.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        px.withUnsafeMutableBytes { p in
            context.render(img, toBitmap: p.baseAddress!, rowBytes: w * 4, bounds: e, format: .RGBA8, colorSpace: cs)
        }
        return Picture8(width: w, height: h, rgba: px)
    }

    /// Android's createScaledBitmap(filter = true): bilinear at pixel centres, no pre-blur, rounded.
    func scaled(_ tw: Int, _ th: Int) -> Picture8 {
        var out = [UInt8](repeating: 255, count: tw * th * 4)
        let sx = Float(width) / Float(tw), sy = Float(height) / Float(th)
        rgba.withUnsafeBufferPointer { src in
            for y in 0..<th {
                let fy = min(max((Float(y) + 0.5) * sy - 0.5, 0), Float(height - 1))
                let y0 = Int(fy), y1 = min(y0 + 1, height - 1), wy = fy - Float(y0)
                for x in 0..<tw {
                    let fx = min(max((Float(x) + 0.5) * sx - 0.5, 0), Float(width - 1))
                    let x0 = Int(fx), x1 = min(x0 + 1, width - 1), wx = fx - Float(x0)
                    let a = (y0 * width + x0) * 4, b = (y0 * width + x1) * 4, c = (y1 * width + x0) * 4, d = (y1 * width + x1) * 4
                    let o = (y * tw + x) * 4
                    for ch in 0..<3 {
                        let top = Float(src[a + ch]) * (1 - wx) + Float(src[b + ch]) * wx
                        let bot = Float(src[c + ch]) * (1 - wx) + Float(src[d + ch]) * wx
                        out[o + ch] = UInt8(min(max((top * (1 - wy) + bot * wy).rounded(), 0), 255))
                    }
                }
            }
        }
        return Picture8(width: tw, height: th, rgba: out)
    }

    /// A rectangle of it (Android Bitmap.createBitmap(src, x, y, w, h)).
    func cropped(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> Picture8 {
        var out = [UInt8](repeating: 0, count: w * h * 4)
        rgba.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for row in 0..<h {
                    let s = ((y + row) * width + x) * 4
                    dst.baseAddress!.advanced(by: row * w * 4).update(from: src.baseAddress!.advanced(by: s), count: w * 4)
                }
            }
        }
        return Picture8(width: w, height: h, rgba: out)
    }

    /// A quarter turn anticlockwise (Android: Matrix().postRotate(-90f)).
    func turnedAnticlockwise() -> Picture8 {
        var out = [UInt8](repeating: 0, count: rgba.count)
        // new size h x w; pixel (x, y) goes to (y, w - 1 - x)
        for y in 0..<height {
            for x in 0..<width {
                let s = (y * width + x) * 4, d = ((width - 1 - x) * height + y) * 4
                out[d] = rgba[s]; out[d + 1] = rgba[s + 1]; out[d + 2] = rgba[s + 2]; out[d + 3] = rgba[s + 3]
            }
        }
        return Picture8(width: height, height: width, rgba: out)
    }

    /// A BGRA pixel buffer for Core ML's image input.
    func pixelBuffer() -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        guard let buf = pb else { return nil }
        CVPixelBufferLockBaseAddress(buf, [])
        let row = CVPixelBufferGetBytesPerRow(buf)
        let base = CVPixelBufferGetBaseAddress(buf)!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let s = (y * width + x) * 4, d = y * row + x * 4
                base[d] = rgba[s + 2]; base[d + 1] = rgba[s + 1]; base[d + 2] = rgba[s]; base[d + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(buf, [])
        return buf
    }

    private static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                     .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
}
