import CoreGraphics
import Foundation
import ImageFlowSync
import ImageIO
import UniformTypeIdentifiers

/// The small picture of a book that goes with its versions (`SyncPicturesHere.cover`), made from the preview of its first sheet: 320 pixels along the longer edge, as the Electron app's.
public enum CoverPicture {
    static let edge = 320

    /// `rightHalf`: the sheet is a cover with back, spine and front, or a page beside an empty one, and only the right one of the two is wanted. nil for a file that is no picture.
    public static func jpeg(of preview: URL, rightHalf: Bool) -> Data? {
        // Read smaller at once: a preview is 2400 pixels wide.
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: edge * 4] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(preview as CFURL, nil), let sheet = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let left = rightHalf ? sheet.width / 2 : 0, page = CGRect(x: left, y: 0, width: sheet.width - left, height: sheet.height)
        guard let front = sheet.cropping(to: page) else { return nil }
        let scale = min(1, Double(edge) / Double(max(front.width, front.height)))
        let width = max(1, Int((Double(front.width) * scale).rounded())), height = max(1, Int((Double(front.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        // A page without a colour of its own is paper.
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(front, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let picture = context.makeImage() else { return nil }
        for quality in [0.9, 0.6, 0.3] {
            let bytes = NSMutableData()
            guard let target = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(target, picture, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(target), bytes.length <= SyncRemote.maximumCoverSize { return bytes as Data }
        }
        return nil
    }
}
