import Foundation
import ImageIO

/// The picture that a template brings of itself (`preview` in defineTemplate): the rules of desktop/template-preview-file.ts for one that the library shows.
enum TemplatePicture {
    private static let types = ["png": "public.png", "jpg": "public.jpeg", "jpeg": "public.jpeg", "webp": "org.webmproject.webp"]
    private static let largest = 2 << 20

    /// Its path in the template, or nil for one that could lead out of it or is of another kind.
    static func path(_ declared: String) -> String? {
        guard declared.utf16.count <= 200, !declared.contains("\\"), !declared.contains("\0"), !declared.hasPrefix("/") else { return nil }
        let path = declared.hasPrefix("./") ? String(declared.dropFirst(2)) : declared, parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(where: { $0.isEmpty || $0.hasPrefix(".") || $0 == "node_modules" }), types[(path as NSString).pathExtension.lowercased()] != nil else { return nil }
        return path
    }

    /// Of a template with these files. nil when it names none, or one that cannot be shown.
    static func path(_ declared: String?, in files: [String: Data]) -> String? {
        guard let path = declared.flatMap(path), let bytes = files[path], bytes.count <= largest, let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetType(source) as String? == types[(path as NSString).pathExtension.lowercased()],
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any], let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width * height <= 40_000_000 else { return nil }
        return path
    }
}
