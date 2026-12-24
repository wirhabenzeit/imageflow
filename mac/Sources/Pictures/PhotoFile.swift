import CoreGraphics
import Foundation
import ImageIO

/// What a photo file says of itself, and its preview: the part of desktop/photos.ts and src/photo-metadata.ts that the editor needs.
enum PhotoFile {
    static let unsupported = PictureProblem(state: .unreadable, text: "Original unavailable: Use JPEG, PNG, WebP, AVIF or HEIC images.")
    private static let types: Set<String> = ["public.jpeg", "public.png", "org.webmproject.webp", "public.avif", "public.avci", "public.heic", "public.heif"]

    struct Contents: Sendable {
        /// SHA-256 of the file. Its preview is stored under this name (`PictureDigest`).
        var digest: String
        var facts: PictureFacts
        /// Whether the file goes on to its end: one that is still being written does not.
        var isWhole: Bool
    }

    /// Its size and when, where and with what it was taken, from the head of the file.
    static func facts(of file: URL) -> PictureFacts? {
        CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary).flatMap(facts)
    }

    /// Reads the file, and stores its preview where the store has none of these bytes.
    static func read(_ file: URL, into store: PicturePreviewStore) throws -> Contents {
        let data = try Data(contentsOf: file)
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary), let facts = facts(source) else { throw unsupported }
        let digest = PictureHash.sha256(data), isWhole = PicturePreview.type(of: data) == nil || PicturePreview.isWhole(data)
        if store.path(digest) == nil {
            guard let image = PicturePreview.decode(source, at: PicturePreview.edge) else { throw PictureProblem(state: .unreadable, text: "Original unavailable: The picture could not be decoded.") }
            let transparent = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
            try store.put(digest, try PicturePreview.stripped(PicturePreview.encode(image, as: transparent ? .png : .jpeg, quality: PicturePreview.quality)))
        }
        return Contents(digest: digest, facts: facts, isWhole: isWhole)
    }

    private static func facts(_ source: CGImageSource) -> PictureFacts? {
        guard let type = CGImageSourceGetType(source) as String?, types.contains(type) else { return nil }
        // A moving picture; a HEIC may hold a burst, of which the primary one counts.
        if type == "public.png" || type == "org.webmproject.webp", CGImageSourceGetCount(source) > 1 { return nil }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        let isTurned = properties[kCGImagePropertyOrientation] as? Int ?? 1 >= 5
        var facts = PictureFacts(width: isTurned ? height : width, height: isTurned ? width : height)
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
        // When it was taken, else when it was digitized; never when the file was changed.
        for (time, offset) in [(kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifOffsetTimeOriginal), (kCGImagePropertyExifDateTimeDigitized, kCGImagePropertyExifOffsetTimeDigitized)] {
            guard let text = exif[time] as? String, let dateTime = Self.dateTime(text) else { continue }
            facts.captured = PictureCapture(dateTime: dateTime, offset: (exif[offset] as? String).flatMap(Self.offset))
            break
        }
        if (gps[kCGImagePropertyGPSStatus] as? String)?.uppercased() != "V",
           let latitude = coordinate(gps[kCGImagePropertyGPSLatitude], gps[kCGImagePropertyGPSLatitudeRef], "N", "S", 90),
           let longitude = coordinate(gps[kCGImagePropertyGPSLongitude], gps[kCGImagePropertyGPSLongitudeRef], "E", "W", 180) {
            (facts.latitude, facts.longitude) = (latitude, longitude)
        }
        (facts.cameraMake, facts.cameraModel) = (label(tiff[kCGImagePropertyTIFFMake]), label(tiff[kCGImagePropertyTIFFModel]))
        return facts
    }

    /// `exifDateTime`: no blanks, no `0000:00:00`, no day that does not exist.
    static func dateTime(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        guard text.range(of: #"^\d{4}[:-]\d{2}[:-]\d{2}[ T]\d{2}:\d{2}:\d{2}$"#, options: .regularExpression) != nil else { return nil }
        let parts = text.split { !$0.isASCII || !$0.isNumber }.map(String.init), numbers = parts.compactMap(Int.init)
        guard numbers.count == 6, numbers[0] >= 1800, (1...12).contains(numbers[1]), numbers[3] < 24, numbers[4] < 60, numbers[5] < 60 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let month = calendar.date(from: DateComponents(year: numbers[0], month: numbers[1])), let days = calendar.range(of: .day, in: .month, for: month), days.contains(numbers[2]) else { return nil }
        return parts[0...2].joined(separator: "-") + "T" + parts[3...5].joined(separator: ":")
    }
    /// `exifOffset`: from −12:00 to +14:00.
    static func offset(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        guard text.range(of: #"^[+-]\d{2}:\d{2}$"#, options: .regularExpression) != nil, let hours = Int(text.dropFirst().prefix(2)), let minutes = Int(text.suffix(2)) else { return nil }
        let all = hours * 60 + minutes, isWest = text.hasPrefix("-")
        guard minutes < 60, all <= (isWest ? 12 : 14) * 60 else { return nil }
        return isWest && all == 0 ? "+00:00" : text
    }
    private static func coordinate(_ value: Any?, _ side: Any?, _ positive: String, _ negative: String, _ limit: Double) -> Double? {
        guard let value = value as? Double, let side = (side as? String)?.trimmingCharacters(in: .whitespaces).uppercased(), side == positive || side == negative, abs(value) <= limit else { return nil }
        return ((side == negative ? -value : value) * 1e7).rounded() / 1e7
    }
    private static func label(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let plain = String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7f })).trimmingCharacters(in: .whitespaces)
        return plain.isEmpty ? nil : String(plain.prefix(100))
    }
}
