import CoreGraphics
import Foundation
import ImageFlowPageChannel
import ImageIO
import UniformTypeIdentifiers

/// Pictures the sheets of a book and its layouts. Nothing here knows which browser draws them (`HiddenPagePreviewRenderer`).
@MainActor
public protocol PreviewRenderer: AnyObject, Sendable {
    /// The sheet a render URL (`/render/<revision>?view=sheet&spread=…`) shows, as a PNG `pixelWidth` wide. A sheet is
    /// ready before the pictures its template draws (`<RenderedImage>`, a map from network tiles, say) are:
    /// `waitForPictures` pictures it once they are done, or their time is up.
    func sheet(url: String, pixelWidth: Int, waitForPictures: Bool) async throws -> SheetPreview
    /// A part of such a sheet, given in parts of it from its top left, as sharp as in a picture of the whole sheet `pixelWidth` wide. Waits for the
    /// pictures that the template draws, and is nil where one is missing: the preview may have it from before. The part it gives is that of the image, which has whole pixels of the sheet.
    func detail(url: String, part: CGRect, pixelWidth: CGFloat) async throws -> (image: CGImage, part: CGRect)?
    /// Has the page show the sheet, so that a detail of it `width` pixels wide comes soon.
    func prepareDetail(url: String, width: CGFloat) async throws
    /// Captures multiple layout preview tiles from one batch render URL, keyed by each tile's choice
    /// ID: the layout's ID, or `"__blank__"` for the blank page a full facing sheet can split off.
    /// Without `waitForPictures`, a picture the template draws (a map) that is not kept
    /// from before is left out, and the result says so (`isOwed`). A batch whose task is cancelled ends soon.
    func pngBatch(url: String, tilePixelWidth: Int, waitForPictures: Bool) async throws -> PreviewBatchResult
    /// Returns when a batch that is drawn may be pictured.
    var beforePictured: (@MainActor () async -> Void)? { get set }
    func close() async
}

public struct SheetPreview: Sendable {
    /// What became of the pictures the sheet's template draws.
    public enum Pictures: String, Sendable {
        /// All drawn, or the sheet has none.
        case drawn
        /// Some were still being drawn: the image lacks them.
        case drawing
        /// Some could not be drawn, as with no network: the image shows that, and another attempt may not.
        case failed
    }

    public let png: Data
    public let pictures: Pictures
    /// What the time went into, for the log.
    public var times = ""
    /// Where a drop on the sheet can land, where the renderer says so.
    public var places: SheetPlaces?

    public init(png: Data, pictures: Pictures, times: String = "", places: SheetPlaces? = nil) { (self.png, self.pictures, self.times, self.places) = (png, pictures, times, places) }
}

public enum PreviewImage {
    /// Reads the pixel width and height directly from a PNG's 24-byte IHDR header without decoding the image.
    public static func pngDimensions(_ data: Data) -> CGSize? {
        guard data.count >= 24 else { return nil }
        return data.withUnsafeBytes { raw -> CGSize? in
            guard let b = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            // PNG signature (8 bytes) + IHDR length (4 bytes, 13) + "IHDR" (4 bytes) + width (4) + height (4).
            guard b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47,
                  b[4] == 0x0D, b[5] == 0x0A, b[6] == 0x1A, b[7] == 0x0A,
                  b[12] == 0x49, b[13] == 0x48, b[14] == 0x44, b[15] == 0x52 else { return nil }
            let w = (UInt32(b[16]) << 24) | (UInt32(b[17]) << 16) | (UInt32(b[18]) << 8) | UInt32(b[19])
            let h = (UInt32(b[20]) << 24) | (UInt32(b[21]) << 16) | (UInt32(b[22]) << 8) | UInt32(b[23])
            guard w > 0, h > 0 else { return nil }
            return CGSize(width: Int(w), height: Int(h))
        }
    }

    /// The same of a file, of which no more is read than that. Nil where there is no PNG.
    static func pngDimensions(at file: URL) -> CGSize? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 24)).flatMap { $0 }.flatMap(pngDimensions)
    }

    /// Scales a PNG to `pixelWidth`, keeping its aspect ratio. Returns the data unchanged if it already fits.
    public static func png(_ data: Data, pixelWidth: Int) throws -> Data {
        if let size = pngDimensions(data), Int(size.width) == pixelWidth { return data }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw EditorError("The snapshot was not a PNG image.")
        }
        if image.width == pixelWidth { return data }
        return try png(image, pixelWidth: pixelWidth)
    }

    /// Scales (or copies) an image into a tightly backed `CGImage` whose longest edge is at most `maxEdge`
    /// (and never upscales beyond the source image's own width), keeping its aspect ratio.
    public static func tile(_ image: CGImage, maxEdge: Int) throws -> CGImage {
        let longest = max(image.width, image.height)
        let targetWidth: Int
        if longest <= maxEdge {
            targetWidth = image.width
        } else {
            targetWidth = max(1, Int((Double(image.width) * Double(maxEdge) / Double(longest)).rounded()))
        }
        return try resized(image, pixelWidth: targetWidth)
    }

    /// Scales (or copies) an image into a tightly backed `CGImage` `pixelWidth` wide, keeping its aspect ratio.
    /// Always draws into a fresh context so a `CGImage.cropping(to:)` slice never retains the full capture buffer.
    public static func resized(_ image: CGImage, pixelWidth: Int) throws -> CGImage {
        let height = max(1, Int((Double(pixelWidth) * Double(image.height) / Double(image.width)).rounded()))
        // Some image color spaces (for example HDR/HLG) are not valid for a plain 8-bit RGBA
        // context; fall back to sRGB if creation fails with the image's own space.
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        var context: CGContext?
        if let space = image.colorSpace {
            context = CGContext(data: nil, width: pixelWidth, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: space, bitmapInfo: bitmapInfo)
        }
        if context == nil, let sRGB = CGColorSpace(name: CGColorSpace.sRGB) {
            context = CGContext(data: nil, width: pixelWidth, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: sRGB, bitmapInfo: bitmapInfo)
        }
        guard let context else {
            throw EditorError("Could not resize the preview image.")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: pixelWidth, height: height))
        guard let resized = context.makeImage() else {
            throw EditorError("Could not resize the preview image.")
        }
        return resized
    }

    /// An image as a PNG `pixelWidth` wide, keeping its aspect ratio.
    public static func png(_ image: CGImage, pixelWidth: Int) throws -> Data {
        let resized = try self.resized(image, pixelWidth: pixelWidth)
        let png = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else { throw EditorError("Could not encode the preview image.") }
        CGImageDestinationAddImage(file, resized, nil)
        guard CGImageDestinationFinalize(file) else { throw EditorError("Could not encode the preview image.") }
        return png as Data
    }

    public static func jsonLiteral(_ value: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [value])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }
}

/// What one batch layout preview capture produces: each choice's picture.
public struct PreviewBatchResult: Sendable {
    public let images: [String: CGImage]
    /// Some tiles lack a picture that their template draws.
    public var isOwed = false
    /// What the page spent its time on, for the log.
    public var times = ""
}

/// The strip of colours that a batch page paints just below its tiles (src/capture-sentinel.ts). A picture of the page with the strip of
/// this very batch was painted after its tiles were placed: on a page that is used again, one without it may show the tiles of another sheet.
public struct PreviewSentinel: Sendable {
    public static let cell = 8.0, cells = 3, height = 4.0
    private let first: [Int]

    public init() { first = (0..<3).map { _ in Bool.random() ? Int.random(in: 40...99) : 255 - Int.random(in: 40...99) } }
    private var second: [Int] { first.map { 255 - $0 } }

    /// As the page is told of it, which marks what it draws with it.
    public var text: String { [first, second].map { $0.map { String(format: "%02x", $0) }.joined() }.joined(separator: "-") }

    /// `url` with this strip.
    public func address(_ url: String, restoredOnly: Bool) -> String {
        guard var parts = URLComponents(string: url) else { return url }
        var items = (parts.percentEncodedQueryItems ?? []).filter { $0.name != "sentinel" && $0.name != "pictures" }
        items.append(URLQueryItem(name: "sentinel", value: text))
        if restoredOnly { items.append(URLQueryItem(name: "pictures", value: "restored")) }
        parts.percentEncodedQueryItems = items
        return parts.string ?? url
    }

    /// Whether the strip is at `place` of the image, in pixels (`sentinelMatches`).
    public func isIn(_ image: CGImage, at place: CGRect) -> Bool {
        guard let strip = image.cropping(to: place), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: strip.width, height: strip.height, bitsPerComponent: 8, bytesPerRow: strip.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(strip, in: CGRect(x: 0, y: 0, width: strip.width, height: strip.height))
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        let colors = (0..<Self.cells).map { cell -> [Int] in
            let x = min(strip.width - 1, strip.width * (2 * cell + 1) / (2 * Self.cells)), at = (strip.height / 2 * strip.width + x) * 4
            return (0..<3).map { Int(bytes[at + $0]) }
        }
        func near(_ a: [Int], _ b: [Int], _ tolerance: Int) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= tolerance } }
        return near(colors[0], colors[2], 24) && near(colors[0], first, 64) && near(colors[1], second, 64)
    }
}
