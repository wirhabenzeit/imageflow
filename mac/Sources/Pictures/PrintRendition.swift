import Accelerate
import CoreGraphics
import Foundation
import ImageIO

/// A picture as a printed page takes it (`photoFile` of desktop/photos.ts, rendition `export`): turned, in sRGB, and with no more pixels than the page has use for.
enum PrintRendition {
    /// Sharp writes these at 95 of mozjpeg's scale without subsampling the colours. ImageIO's scale is another one: see mac/README.md for how this was chosen.
    static let quality = 0.98

    /// The pixels across the turned picture when it has more than `width`; nil when it is to stay as it is.
    static func scaled(_ size: (width: Int, height: Int), _ turn: PictureRenditions.Turn, to width: Int?) -> Int? {
        let full = turn.rotation % 180 == 0 ? size.width : size.height
        return width.flatMap { $0 > 0 && $0 < full ? $0 : nil }
    }

    /// Of an upright JPEG in sRGB the bytes themselves are the best print there is.
    static func isUsable(asItIs properties: [CFString: Any], type: String?) -> Bool {
        type == "public.jpeg" && properties[kCGImagePropertyOrientation] as? Int ?? 1 == 1 && properties[kCGImagePropertyColorModel] as? String == kCGImagePropertyColorModelRGB as String
            && (properties[kCGImagePropertyProfileName] == nil || (properties[kCGImagePropertyProfileName] as? String)?.hasPrefix("sRGB") == true)
    }

    /// With the Lanczos filter (3 lobes), on the values as they are stored, as sharp does it.
    static func scale(_ image: CGImage, to width: Int, transparent: Bool) throws -> CGImage {
        let height = max(1, Int((Double(image.height) * Double(width) / Double(image.width)).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw PictureRenditions.Failure("The picture could not be converted.") }
        let info = CGBitmapInfo(rawValue: (transparent ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)
        guard var format = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: space, bitmapInfo: info) else { throw PictureRenditions.Failure("The picture could not be converted.") }
        var from = vImage_Buffer(), to = vImage_Buffer()
        defer { free(from.data); free(to.data) }
        guard vImageBuffer_InitWithCGImage(&from, &format, nil, image, vImage_Flags(kvImageNoFlags)) == kvImageNoError,
              vImageBuffer_Init(&to, vImagePixelCount(height), vImagePixelCount(width), 32, vImage_Flags(kvImageNoFlags)) == kvImageNoError,
              vImageScale_ARGB8888(&from, &to, nil, vImage_Flags(kvImageEdgeExtend)) == kvImageNoError else { throw PictureRenditions.Failure("Not enough memory to convert the picture.") }
        var error = vImage_Error(kvImageNoError)
        guard let made = vImageCreateCGImageFromBuffer(&to, &format, nil, nil, vImage_Flags(kvImageNoFlags), &error)?.takeRetainedValue(), error == kvImageNoError else {
            throw PictureRenditions.Failure("The picture could not be converted.")
        }
        return made
    }
}
