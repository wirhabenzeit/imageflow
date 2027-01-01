import Foundation

/// What the app answers a page that asks it for something (`BookPageServer`, `EditorPage`, `DeclarationsPage`).
public struct PageAnswer: Sendable {
    /// The bytes, or the file that holds them.
    public enum Body: Equatable, Sendable { case data(Data), file(URL) }
    public let status: Int, headers: [String: String], body: Body

    init(_ data: Data, _ type: String, _ more: [String: String] = [:], status: Int = 200) { self.init(.data(data), type, more, status: status) }
    private init(_ body: Body, _ type: String, _ more: [String: String], status: Int) {
        (self.status, self.body) = (status, body)
        headers = ["content-type": type, "x-content-type-options": "nosniff"].merging(more) { $1 }
    }
    private init(status: Int) { (self.status, headers, body) = (status, ["x-content-type-options": "nosniff", "cache-control": "no-store"], .data(Data())) }

    static func nothing(_ status: Int) -> PageAnswer { PageAnswer(status: status) }
    /// Nil for anything but a plain file that is there. `type`: what its name says, unless it is given.
    static func file(_ file: URL, _ type: String? = nil, _ more: [String: String] = [:]) -> PageAnswer? {
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return PageAnswer(.file(file), type ?? self.type(of: file.lastPathComponent), more, status: 200)
    }

    // MARK: The built pages

    /// The document of one of the built pages, under the security policy that it is served with.
    static func document(_ page: BuiltPage, in app: URL, policy: String, _ more: [String: String] = [:]) -> PageAnswer? {
        file(app.appendingPathComponent(page.document), "text/html; charset=utf-8", more.merging(["content-security-policy": policy]) { $1 })
    }
    /// A file of the built pages' `assets`, by its name there: never a path.
    static func asset(_ name: String, in app: URL) -> PageAnswer? {
        func isPlain(_ byte: UInt8) -> Bool { (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 95 || byte == 45 }
        guard let first = name.utf8.first, isPlain(first), name.utf8.allSatisfy({ isPlain($0) || $0 == 46 }) else { return nil }
        return file(app.appendingPathComponent("assets/" + name))
    }

    /// `renderPolicy` of viewer/csp.ts, for a page that draws with a template. `network`: the sites it may reach. `editor`: the origin that may frame it; nil where none may.
    static func policy(_ network: [String] = [], editor: String? = nil) -> String {
        let sites = network.isEmpty ? "" : " " + network.joined(separator: " ")
        return "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'\(sites); connect-src 'self'\(sites); img-src 'self' data: blob:\(sites)"
            + (network.isEmpty ? "" : "; worker-src 'self' blob:; child-src blob:") + "; frame-ancestors \(editor ?? "'none'"); base-uri 'self'" + (editor == nil ? "; form-action 'none'" : "")
    }

    // MARK: Types

    /// By the ending of a name.
    private static let types = ["js": "text/javascript", "css": "text/css", "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "svg": "image/svg+xml", "webp": "image/webp",
                                "avif": "image/avif", "heic": "image/heic", "woff2": "font/woff2", "woff": "font/woff", "ttf": "font/ttf", "otf": "font/otf"]
    static func type(of name: String) -> String { types[(name as NSString).pathExtension.lowercased()] ?? "application/octet-stream" }
}
