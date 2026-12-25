import Foundation
import ImageFlowBookCore
import ImageFlowPictures
import ImageIO

/// The picture that a template shows of itself, as the Book check asks about it (`readTemplatePreview` of desktop/template-preview-file.ts): how large it is, or
/// why the library would not show it.
enum TemplatePreview {
    private static let types = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp"]
    private static let formats = ["public.png": "image/png", "public.jpeg": "image/jpeg", "org.webmproject.webp": "image/webp"]
    private static let largest = 2 << 20

    static func report(_ declared: String, in folder: URL) -> Data {
        var fields: [(String, JSON)]
        do { fields = try read(declared, folder) } catch { fields = [("problem", .string(error.localizedDescription))] }
        return Data(JSONText.compact(Value(.record(fields))))
    }
    private struct Problem: LocalizedError { let errorDescription: String?; init(_ text: String) { errorDescription = text } }

    private static func read(_ declared: String, _ folder: URL) throws -> [(String, JSON)] {
        let parts = (declared.hasPrefix("./") ? String(declared.dropFirst(2)) : declared).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard declared.utf16.count <= 200, !declared.contains("\\"), !declared.contains("\0"), !parts.contains(where: { $0.isEmpty || $0.hasPrefix(".") || $0 == "node_modules" }),
              let type = types[(parts.last! as NSString).pathExtension.lowercased()] else {
            throw Problem("The preview \(declared) is not a PNG, JPEG or WebP file inside the template folder.")
        }
        let shown = "The preview ./" + parts.joined(separator: "/")
        var file = folder
        for part in parts {
            file.appendPathComponent(part)
            guard let values = try? file.resourceValues(forKeys: [.isSymbolicLinkKey]) else { throw Problem(shown + " does not exist in the template folder.") }
            if values.isSymbolicLink == true { throw Problem(shown + " is a symbolic link. Templates must contain their files.") }
        }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), size = values.fileSize ?? 0
        guard values.isRegularFile == true else { throw Problem(shown + " is not a file.") }
        guard size <= largest else { throw Problem(shown + String(format: " is %.1f MB. Use an image of at most 2 MB; about 1200 pixels on the long edge is plenty.", Double(size) / 1_048_576)) }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let found = (CGImageSourceGetType(source) as String?).flatMap({ formats[$0] }),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw Problem(shown + " is not a PNG, JPEG or WebP image.") }
        guard found == type else { throw Problem(shown + " contains a \(found.dropFirst(6).uppercased()) image. Give it a matching file extension.") }
        // The head can be whole while the pixels are not.
        let isWhole = type == "image/webp" || ((try? Data(contentsOf: file)).map(isWholePicture) ?? false)
        guard isWhole, width * height <= 40_000_000, CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) != nil,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw Problem(shown + " is damaged: its pixels cannot be decoded.") }
        let isTurned = properties[kCGImagePropertyOrientation] as? Int ?? 1 >= 5
        return [("width", .number(Double(isTurned ? height : width))), ("height", .number(Double(isTurned ? width : height))), ("type", .string(type)), ("bytes", .number(Double(size)))]
    }
}
