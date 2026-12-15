import Foundation
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// A dumped book (dump-book.ts): the files an export frame asks for, read from disk.
struct DumpedBook: Decodable {
    struct Photo: Decodable { let original: String; let width: Int; let height: Int; let alpha: Bool; let passthrough: Bool }
    let sessionId: String
    let title: String
    let templateHash: String?
    let fonts: [String]
    let photos: [String: Photo]
}

/// Answers imageflow://render as desktop/main.ts's `serve` does for an export session: the page, its built assets,
/// `/data`, the compiled template and photo renditions. Everything else is a 404, as in the app
/// (`/picture/…`, `/place/…`: frames draw <RenderedImage> pictures themselves).
final class BookServer: NSObject, WKURLSchemeHandler {
    let dump: URL
    let dist: URL
    let book: DumpedBook
    private var live = Set<ObjectIdentifier>()
    let renditions: RenditionCache
    /// Serve small proxies of the JPEG renditions instead (export): WebKit lays them out and draws them into the PDF,
    /// and the post-processor puts the full rendition in each proxy's place.
    let proxies: Bool

    init(dump: URL, dist: URL) throws {
        self.dump = dump
        self.dist = dist
        self.book = try JSONDecoder().decode(DumpedBook.self, from: Data(contentsOf: dump.appendingPathComponent("book.json")))
        self.renditions = RenditionCache()
        self.proxies = false
    }

    /// The same book and renditions, served with proxies.
    init(proxying server: BookServer) {
        dump = server.dump
        dist = server.dist
        book = server.book
        renditions = server.renditions
        proxies = true
    }

    var bookURL: URL { URL(string: "imageflow://render/render/\(book.sessionId)")! }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        live.insert(id)
        let url = task.request.url!
        Task.detached(priority: .userInitiated) { [self] in
            let (status, type, body) = await respond(url)
            await MainActor.run {
                guard live.remove(id) != nil else { return }
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": type, "Content-Length": String(body.count), "Cache-Control": "no-store"])!
                task.didReceive(response)
                task.didReceive(body)
                task.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { live.remove(ObjectIdentifier(task)) }

    private func file(_ url: URL) -> (Int, String, Data) {
        guard let data = try? Data(contentsOf: url) else { return notFound }
        return (200, mimeType(url.pathExtension), data)
    }
    private let notFound = (404, "text/plain", Data())

    private func respond(_ url: URL) async -> (Int, String, Data) {
        guard url.host == "render" else { return notFound }
        let path = url.path
        if path.hasPrefix("/assets/"), !path.contains("..") { return file(dist.appendingPathComponent(String(path.dropFirst()))) }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // ["", "render", <session or template hash>, resource…]
        guard parts.count >= 3, parts[1] == "render" else { return notFound }
        let owner = parts[2]
        let resource = parts.dropFirst(3).joined(separator: "/")
        if resource.hasPrefix("template/"), owner == book.sessionId || owner == book.templateHash, !resource.contains("..") {
            return file(dump.appendingPathComponent(resource))
        }
        guard owner == book.sessionId else { return notFound }
        if resource.isEmpty { return file(dist.appendingPathComponent("index.html")) }
        if resource == "data" { return file(dump.appendingPathComponent("data.json")) }
        if let request = PhotoRequest(resource), let photo = book.photos[request.id] {
            do {
                let (data, type) = try await renditions.rendition(photo, request)
                if proxies, type == "image/jpeg" { return (200, type, try await renditions.proxy(of: data)) }
                return (200, type, data)
            } catch {
                NSLog("Photo %@ failed: %@", request.id, String(describing: error))
                return (500, "text/plain", Data())
            }
        }
        return notFound
    }
}

/// `(turned/<rotation>[m]/)?(photo|proof-photo|thumb)/<id>(/<width>)?`, as desktop/main.ts matches it.
struct PhotoRequest: Hashable {
    let id: String
    let rotation: Int
    let mirror: Bool
    let width: Int?
    let thumb: Bool

    init?(_ resource: String) {
        var parts = resource.split(separator: "/").map(String.init)
        var rotation = 0, mirror = false
        if parts.first == "turned", parts.count >= 2 {
            let key = parts[1]
            mirror = key.hasSuffix("m")
            guard let value = Int(mirror ? String(key.dropLast()) : key), [0, 90, 180, 270].contains(value) else { return nil }
            rotation = value
            parts.removeFirst(2)
        }
        guard parts.count == 2 || parts.count == 3, ["photo", "proof-photo", "thumb"].contains(parts[0]) else { return nil }
        id = parts[1]
        width = parts.count == 3 ? Int(parts[2]) : nil
        if parts.count == 3, width == nil { return nil }
        thumb = parts[0] == "thumb"
        self.rotation = rotation
        self.mirror = mirror
    }
}

/// Export renditions with ImageIO instead of sharp (desktop/photos.ts `photoFile`): the original when nothing changes
/// it, else upright, mirrored then turned, and resampled to the requested width, as JPEG Q95 4:4:4 (PNG with alpha).
actor RenditionCache {
    private var made: [String: (Data, String)] = [:]
    private var proxies: [Data: Data] = [:]
    static let proxySize = 1024

    /// Every JPEG rendition served so far (`<n>.jpg`), with the proxy served in its place if any (`<n>.proxy.jpg`), for
    /// the post-processor to put back in place of WebKit's decoded copies.
    func write(to folder: URL) throws -> Int {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var index = 0
        for (data, type) in made.values where type == "image/jpeg" {
            index += 1
            try data.write(to: folder.appendingPathComponent("\(index).jpg"))
            try proxies[data]?.write(to: folder.appendingPathComponent("\(index).proxy.jpg"))
        }
        return index
    }

    /// A small upright JPEG for WebKit to draw in place of `full`. Each proxy is a different number of pixels wide
    /// (`proxySize` + n), so the post-processor tells apart the renditions of one photo at different sizes, whose
    /// pictures look alike.
    func proxy(of full: Data) throws -> Data {
        if let made = proxies[full] { return made }
        guard let source = CGImageSourceCreateWithData(full as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Self.proxySize * 2] as CFDictionary) else { throw ShellError("Cannot make a proxy") }
        let width = Self.proxySize + proxies.count
        let height = max(1, Int((Double(width) * Double(image.height) / Double(image.width)).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ShellError("No context") }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ShellError("Cannot encode a proxy") }
        proxies[full] = data as Data
        return data as Data
    }

    func rendition(_ photo: DumpedBook.Photo, _ request: PhotoRequest) throws -> (Data, String) {
        let key = "\(photo.original)|\(request.rotation)|\(request.mirror)|\(request.width ?? 0)|\(request.thumb)"
        if let cached = made[key] { return cached }
        let fullWidth = request.rotation % 180 != 0 ? photo.height : photo.width
        let resample = request.thumb ? 240 : request.width.flatMap { $0 < fullWidth ? $0 : nil }
        let turned = request.rotation != 0 || request.mirror
        let original = URL(fileURLWithPath: photo.original)
        let result: (Data, String)
        if resample == nil, !turned, photo.passthrough {
            result = (try Data(contentsOf: original), mimeType(original.pathExtension))
        } else {
            guard let source = CGImageSourceCreateWithURL(original as CFURL, nil) else { throw ShellError("ImageIO cannot read \(photo.original)") }
            let longEdge = max(photo.width, photo.height)
            let size = resample.map { Int((Double(longEdge) * Double($0) / Double(fullWidth)).rounded(.up)) } ?? longEdge
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size, kCGImageSourceShouldCacheImmediately: true,
            ]
            guard var image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw ShellError("ImageIO cannot decode \(photo.original)") }
            if turned { image = try orient(image, rotation: request.rotation, mirror: request.mirror) }
            let type = photo.alpha ? UTType.png : UTType.jpeg
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { throw ShellError("No image destination") }
            CGImageDestinationAddImage(destination, image, photo.alpha ? nil : [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw ShellError("Encoding \(photo.original) failed") }
            result = (data as Data, type.preferredMIMEType!)
        }
        made[key] = result
        return result
    }

    /// Mirrored left to right first, then turned clockwise.
    private func orient(_ image: CGImage, rotation: Int, mirror: Bool) throws -> CGImage {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let quarter = rotation % 180 != 0
        let outW = quarter ? h : w, outH = quarter ? w : h
        guard let context = CGContext(data: nil, width: Int(outW), height: Int(outH), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ShellError("No context") }
        context.interpolationQuality = .high
        // Core Graphics' y axis points up, so a clockwise turn on screen is a negative angle here.
        context.translateBy(x: outW / 2, y: outH / 2)
        context.rotate(by: -CGFloat(rotation) * .pi / 180)
        if mirror { context.scaleBy(x: -1, y: 1) }
        context.draw(image, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        guard let result = context.makeImage() else { throw ShellError("No image") }
        return result
    }
}

struct ShellError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func mimeType(_ ext: String) -> String {
    switch ext.lowercased() {
    case "html": return "text/html; charset=utf-8"
    case "js", "mjs": return "text/javascript; charset=utf-8"
    case "css": return "text/css; charset=utf-8"
    case "json": return "application/json"
    case "svg": return "image/svg+xml"
    case "woff2": return "font/woff2"
    case "woff": return "font/woff"
    case "ttf": return "font/ttf"
    case "otf": return "font/otf"
    default: return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }
}
