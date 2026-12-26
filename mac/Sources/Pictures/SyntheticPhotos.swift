import CoreGraphics
import Foundation

/// The two photos of the synthetic books in which layouts are tried (`fixtureAssets` of desktop/fixtures.ts): a graded sky over a ground, with a grid, so that a crop and
/// a distortion can be seen.
public enum SyntheticPhotos {
    private static let photos = [(id: "fixture-photo-landscape", name: "landscape-3x2", width: 2400, height: 1600), (id: "fixture-photo-portrait", name: "portrait-2x3", width: 1600, height: 2400)]
    /// Another one when the pattern changes.
    private static let version = "1"

    /// By the ids they have in those books. Drawn once and kept in `folder`.
    public static func all(in folder: URL) async throws -> [String: PagePicture] {
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var all: [String: PagePicture] = [:]
            for photo in photos {
                let file = folder.appendingPathComponent(photo.name + "-" + version + ".jpg")
                if !FileManager.default.fileExists(atPath: file.path) { try FullColorJPEG.encode(pattern(photo.width, photo.height), quality: 90).write(to: file, options: .atomic) }
                all[photo.id] = PagePicture(standIn: file, width: photo.width, height: photo.height)
            }
            return all
        }.value
    }

    private static func pattern(_ width: Int, _ height: Int) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw PictureRenditions.Failure("Not enough memory to draw a synthetic photo.")
        }
        func color(_ hex: Int, _ alpha: Double = 1) -> CGColor { CGColor(srgbRed: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: alpha) }
        let wide = Double(width), high = Double(height), stroke = (max(wide, high) / 400).rounded()
        // From the top, as pages are.
        context.translateBy(x: 0, y: high)
        context.scaleBy(x: 1, y: -1)
        if let sky = CGGradient(colorsSpace: space, colors: [color(0x7fa7c9), color(0xd9e4ea), color(0x6f8a5a), color(0x3f5636)] as CFArray, locations: [0, 0.62, 0.62, 1]) {
            context.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: high), options: [])
        }
        func lines(_ parts: Int) {
            for i in 1..<parts {
                let (x, y) = (wide * Double(i) / Double(parts), high * Double(i) / Double(parts))
                context.strokeLineSegments(between: [CGPoint(x: x, y: 0), CGPoint(x: x, y: high), CGPoint(x: 0, y: y), CGPoint(x: wide, y: y)])
            }
        }
        context.setStrokeColor(color(0xffffff, 0.35))
        context.setLineWidth(stroke)
        lines(10)
        context.setStrokeColor(color(0xc0392b))
        context.setLineWidth(stroke * 2)
        lines(3)
        let radius = min(wide, high) / 12
        context.strokeEllipse(in: CGRect(x: wide / 2 - radius, y: high / 2 - radius, width: radius * 2, height: radius * 2))
        context.stroke(CGRect(x: stroke, y: stroke, width: wide - stroke * 2, height: high - stroke * 2))
        guard let image = context.makeImage() else { throw PictureRenditions.Failure("Not enough memory to draw a synthetic photo.") }
        return image
    }
}
