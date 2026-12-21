import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The bytes of a preview: what is kept of the one a library hands over, and when two show the same picture.
enum PicturePreview {
    /// Previews are kept at most this long on their long edge.
    static let edge = 1400
    /// JPEG quality of ImageIO, which is another scale than mozjpeg's 82: on 51 real photos at 700 px, 0.5 had its error
    /// (33.2 dB to 32.6) at 9% more bytes. 0.72 took 1.8 times mozjpeg's.
    static let quality = 0.5

    struct Failure: LocalizedError { let errorDescription: String?; init(_ text: String) { errorDescription = text } }
    enum Kind { case jpeg, png }

    private static let pngSignature = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])

    static func type(of data: Data) -> Kind? {
        if data.starts(with: [0xff, 0xd8]) { return .jpeg }
        return data.starts(with: pngSignature) ? .png : nil
    }

    /// The bytes without the segments a renderer writes anew each time (EXIF, XMP, comments; not the colour profile), so
    /// that two renders of the same pixels are equal. `strippedPreview` of desktop/provided-photos.ts, byte for byte.
    static func stripped(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        switch type(of: data) {
        case .jpeg?:
            let broken = Failure("The preview is not a whole JPEG image.")
            var kept = Data(bytes[0..<2]), at = 2
            while at < bytes.count {
                guard bytes[at] == 0xff else { throw broken }
                var marker = at + 1
                while marker < bytes.count, bytes[marker] == 0xff { marker += 1 }
                guard marker < bytes.count else { throw broken }
                let code = bytes[marker]
                // From the start of the scan on, everything is kept.
                if code == 0xda || code == 0xd9 { kept.append(contentsOf: bytes[at...]); break }
                if code == 0x01 || (0xd0...0xd7).contains(code) { kept.append(contentsOf: bytes[at...marker]); at = marker + 1; continue }
                guard marker + 2 < bytes.count else { throw broken }
                let length = Int(bytes[marker + 1]) << 8 | Int(bytes[marker + 2]), end = marker + 1 + length
                guard length >= 2, end <= bytes.count else { throw broken }
                if code != 0xe1 && code != 0xfe { kept.append(contentsOf: bytes[at..<end]) }
                at = end
            }
            return kept
        case .png?:
            let broken = Failure("The preview is not a whole PNG image.")
            var kept = pngSignature, at = 8
            while at < bytes.count {
                guard at + 12 <= bytes.count else { throw broken }
                let end = at + 12 + bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
                guard end <= bytes.count else { throw broken }
                let chunk = String(decoding: bytes[at + 4..<at + 8], as: UTF8.self)
                if !["tEXt", "zTXt", "iTXt", "tIME", "eXIf"].contains(chunk) { kept.append(contentsOf: bytes[at..<end]) }
                at = end
                if chunk == "IEND" { break }
            }
            return kept
        case nil: throw Failure("A preview must be a JPEG or PNG image.")
        }
    }

    /// A library's preview as the book keeps and syncs it: stripped, at most 1400 px and compact, with its colour
    /// profile; a transparent one stays a PNG. What came in stays where that is no larger. The rules are
    /// `compactPreview`'s, the encoder is ImageIO, so the bytes are not (see `PictureDigest`).
    static func compact(_ data: Data) throws -> Data {
        let input = try stripped(data)
        guard isWhole(input), let source = CGImageSourceCreateWithData(input as CFData, nil), let image = decode(source, at: edge) else {
            throw Failure("The preview could not be decoded.")
        }
        let transparent = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let compact = try stripped(encode(image, as: transparent ? .png : .jpeg, quality: quality))
        return compact.count < input.count ? compact : input
    }

    /// The first picture, at most `edge` px long and never enlarged, decoded straight to that size and turned upright.
    static func decode(_ source: CGImageSource, at edge: Int?) -> CGImage? {
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let size = pixelSize(source) else { return nil }
        let long = max(size.width, size.height)
        return CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: min(edge ?? long, long),
        ] as CFDictionary)
    }

    static func encode(_ image: CGImage, as kind: Kind, quality: Double) throws -> Data {
        let data = NSMutableData()
        let type = kind == .png ? UTType.png : UTType.jpeg
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { throw Failure("The picture could not be written.") }
        CGImageDestinationAddImage(destination, image, (kind == .png ? [:] : [kCGImageDestinationLossyCompressionQuality: quality]) as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure("The picture could not be written.") }
        return data as Data
    }

    static func pixelSize(_ source: CGImageSource) -> (width: Int, height: Int)? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        return (width, height)
    }
    static func pixelSize(_ data: Data) -> (width: Int, height: Int)? { CGImageSourceCreateWithData(data as CFData, nil).flatMap(pixelSize) }

    /// Whether an image is there to its end. ImageIO draws a truncated JPEG with a grey rest and calls it fine, so the
    /// file's own structure is walked first.
    static func isWhole(_ data: Data) -> Bool {
        switch type(of: data) {
        case .jpeg?: guard endsJPEG(data) else { return false }
        case .png?: guard endsPNG(data) else { return false }
        case nil: return false
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return decode(source, at: 64) != nil && CGImageSourceGetStatusAtIndex(source, CGImageSourceGetPrimaryImageIndex(source)) == .statusComplete
    }

    /// Whether the JPEG's segments and scans lead to its end marker.
    private static func endsJPEG(_ data: Data) -> Bool {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var at = 2, scanned = false
            while at + 1 < bytes.count {
                guard bytes[at] == 0xff else { return false }
                let code = bytes[at + 1]
                if code == 0xff { at += 1; continue }
                if code == 0xd9 { return scanned }
                if code == 0x01 || (0xd0...0xd7).contains(code) { at += 2; continue }
                guard at + 3 < bytes.count else { return false }
                let length = Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
                guard length >= 2 else { return false }
                at += 2 + length
                guard code == 0xda else { continue }
                scanned = true
                // The coded picture, up to a marker that is no stuffed byte and no restart.
                while at + 1 < bytes.count, bytes[at] != 0xff || bytes[at + 1] == 0 || (0xd0...0xd7).contains(bytes[at + 1]) { at += 1 }
            }
            return false
        }
    }
    private static func endsPNG(_ data: Data) -> Bool {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var at = 8
            while at + 12 <= bytes.count {
                let end = at + 12 + (0..<4).reduce(0) { $0 << 8 | Int(bytes[at + $1]) }
                guard end <= bytes.count else { return false }
                if bytes[at + 4] == 0x49, bytes[at + 5] == 0x45, bytes[at + 6] == 0x4e, bytes[at + 7] == 0x44 { return true }
                at = end
            }
            return false
        }
    }

    /// Whether two previews show the same picture, whoever encoded them: their brightness and colour in cells of a few
    /// pixels, where the noise of a JPEG averages out. Equal bytes tell this only for one encoder. It is asked only where
    /// a wrong yes costs a render (`PictureFetch`), never to decide that a picture has not changed.
    static func looksSame(_ one: Data, _ other: Data) -> Bool {
        if one == other { return true }
        guard let a = cells(one), let b = cells(other), a.width == b.width, a.height == b.height else { return false }
        var total = 0
        for (x, y) in zip(a.values, b.values) {
            let difference = abs(Int(x) - Int(y))
            if difference > 6 { return false }
            total += difference
        }
        return Double(total) / Double(a.values.count) < 0.7
    }
    private static func cells(_ data: Data) -> (width: Int, height: Int, values: [UInt8])? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = decode(source, at: nil), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let long = Double(max(image.width, image.height)), scale = min(1, 175 / long)
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        var values = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = values.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? (width, height, values) : nil
    }
}
