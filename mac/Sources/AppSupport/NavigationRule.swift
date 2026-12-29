import Foundation

/// Where one of the app's web views may navigate. The book's template runs in these views, so only the app decides
/// where the page itself goes: the rule Electron has for its windows (`will-frame-navigate` in
/// desktop/document-session.ts, `will-navigate` and `will-redirect` on its render windows).
///
/// - The top-level page may load the one URL the app sent the view to (`page`), and nothing else.
/// - A frame inside it may load an empty document (`about:blank`, `about:srcdoc`), which keeps the origin of the
///   page that made it. In the editor it may also load a render view of this book (`<frames>/render/<id>`, no
///   resource below it). A preview page has no such frames; it may load `blob:` documents of its own origin, which
///   Electron leaves to the content security policy of its render windows (a trusted template's allows them).
///
/// Popups and downloads are never allowed, so they need no rule.
public final class NavigationRule {
    /// The URL the app last sent the view to. Change it before navigating the view.
    var page: String
    /// Any URL of the origin that serves render views; nil when the page embeds none.
    let frames: String?

    public init(page: String, frames: String? = nil) {
        self.page = page
        self.frames = frames
    }

    public func allows(_ url: String, isMainFrame: Bool) -> Bool {
        if isMainFrame { return Self.same(url, page) }
        if Self.isEmptyDocument(url) { return true }
        guard let frames else { return url.hasPrefix("blob:") && Self.sameOrigin(String(url.dropFirst(5)), page) }
        guard Self.sameOrigin(url, frames), let target = Self.web(url) else { return false }
        // Matched as sent, so an encoded slash or dot segment cannot stand for another path.
        return target.encodedPath.range(of: "^/render/[A-Za-z0-9-]+$", options: .regularExpression) != nil
    }

    /// Whether two URLs load the same page. Engines report a URL in their own spelling (`'` as `%27`), so path and
    /// query are compared decoded; the fragment never reaches the server.
    static func same(_ first: String, _ second: String) -> Bool {
        guard let a = web(first), let b = web(second) else { return first == "about:blank" && second == "about:blank" }
        return a.scheme == b.scheme && a.host == b.host && a.port == b.port &&
            a.encodedPath.removingPercentEncoding == b.encodedPath.removingPercentEncoding &&
            a.query?.removingPercentEncoding == b.query?.removingPercentEncoding
    }

    private static func sameOrigin(_ first: String, _ second: String) -> Bool {
        guard let a = web(first), let b = web(second) else { return false }
        return a.scheme == b.scheme && a.host == b.host && a.port == b.port
    }

    private static func isEmptyDocument(_ url: String) -> Bool {
        let base = url.prefix { $0 != "#" && $0 != "?" }
        return base == "about:blank" || base == "about:srcdoc"
    }

    /// What the app answers itself, in the process (`BookPageServer`): over https on macOS, or custom schemes on iPadOS.
    private static let served: Set<String> = ["editor", "render"]
    private static let appSchemes: [String: String] = ["imageflow-editor": "editor", "imageflow-render": "render"]

    /// The parts of a URL without credentials that the app serves: over loopback http, https, or custom app schemes.
    private static func web(_ url: String) -> (scheme: String, host: String, port: Int, encodedPath: String, query: String?)? {
        guard let parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(),
              parts.user == nil, parts.password == nil, let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        let allowed = scheme == "http"
            || (scheme == "https" && served.contains(host) && parts.port == nil)
            || (appSchemes[scheme] == host && parts.port == nil)
        guard allowed else { return nil }
        return (scheme, host, parts.port ?? 80,
                parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath, parts.percentEncodedQuery)
    }
}
