import Foundation
import ImageFlowTemplateCompiler

/// The page that runs a compiled template to learn what it declares: `view=declarations` of src/render.tsx, in the built editor app. Nothing serves it: each of
/// its requests is answered here, from that app and the one template, and all others are refused. It is given no photo, text or file of the book, and draws nothing.
public struct DeclarationsPage: Sendable {
    public struct Answer: Sendable {
        /// The bytes, or the file that holds them.
        public enum Body: Equatable, Sendable { case data(Data), file(URL) }
        public let headers: [String: String]
        public let body: Body
    }

    /// src/main.tsx starts the render app on this host name. Nothing resolves it.
    #if os(macOS)
    public static let defaultOrigin = "https://render"
    #else
    public static let defaultOrigin = "imageflow-render://render"
    #endif
    static let origin = defaultOrigin
    /// `renderPolicy` (desktop/csp.ts) without a site: declarations need no network.
    static let policy = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; connect-src 'self'; img-src 'self' data: blob:"
        + "; frame-ancestors 'none'; base-uri 'self'; form-action 'none'"
    /// `assetTypes` (desktop/project.ts)
    private static let types = ["js": "text/javascript", "css": "text/css", "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "svg": "image/svg+xml", "webp": "image/webp",
                                "woff2": "font/woff2", "woff": "font/woff", "ttf": "font/ttf", "otf": "font/otf"]

    /// Waits until the template has loaded or failed, and answers with the JSON that `DefaultFormatDeclarations(reported:)` reads.
    public static let script = """
        new Promise((done) => { const look = () => {
          const status = window.imageflowRenderStatus;
          if (window.imageflowDefaultFormat !== undefined) done(JSON.stringify({ info: window.imageflowTemplate, defaultFormatId: window.imageflowDefaultFormat }));
          else if (status) done(JSON.stringify(status.state === 'error' ? { error: status.message, issues: status.declarationIssues } : { error: 'The template did not load.' }));
          else setTimeout(look, 20);
        }; look(); })
        """

    public let url: String
    private let scheme: String
    private let host: String
    private let path: String
    private let app: URL
    private let files: [String: Data]
    private let data: Data

    /// `file`: the compiled template (`BookTemplate.Outcome.bundle`). `app`: the folder of the built editor app. `templateID`: of the template that the book names, which the page
    /// compares with the one that is there. `format`: the one the declarations are to be for; nil for the template's default one. Nil when the file is no whole bundle. Not for the main thread: it reads the file.
    public init?(bundle file: URL, app: URL, templateID: String, format: String? = nil, origin: String = Self.defaultOrigin) {
        guard let encoded = try? Data(contentsOf: file), let bundle = TemplateBundle(encoded: encoded) else { return nil }
        self.init(bundle, name: file.deletingPathExtension().lastPathComponent, app: app, templateID: templateID, format: format, origin: origin)
    }

    /// `name` is part of the addresses that a template may put into its declarations: the same one for the same bundle.
    init?(_ bundle: TemplateBundle, name: String, app: URL, templateID: String, format: String? = nil, origin: String = Self.defaultOrigin) {
        guard let parts = URLComponents(string: origin), let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        self.scheme = scheme
        self.host = host
        path = "/render/" + name
        url = origin + path + "?view=declarations"
        let base = origin + path + "/template/"
        (self.app, files) = (app, bundle.files)
        // Without its styles: no declaration depends on them. Without a format the page takes the template's default one.
        let book = Book(project: .init(template: .init(id: templateID), format: format), template: .init(script: base + "template.js", assets: bundle.urls.mapValues { base + $0 }, pictureScopes: bundle.pictureScopes))
        guard let data = try? JSONEncoder().encode(book) else { return nil }
        self.data = data
    }

    /// What the page needs of `RenderProject` (src/desktop.ts).
    private struct Book: Encodable {
        struct Project: Encodable {
            struct Named: Encodable { let id: String }
            let title = "", template: Named, format: String?, spreads: [String] = []
        }
        struct Template: Encodable { let script: String, assets: [String: String], pictureScopes: [String: String] }
        let project: Project, mode = "edit", photos: [String: String] = [:], texts: [String: String] = [:], files: [String: String] = [:], template: Template
    }

    /// Nil for what the page is not to have.
    public func answer(_ address: String) -> Answer? {
        guard let parts = URLComponents(string: address), parts.scheme?.lowercased() == scheme, parts.host?.lowercased() == host, parts.port == nil, parts.user == nil, parts.password == nil else { return nil }
        let asked = parts.percentEncodedPath
        switch asked {
        case path: return file("index.html", type: "text/html; charset=utf-8", ["content-security-policy": Self.policy])
        case path + "/data": return Answer(headers: Self.headers("application/json; charset=utf-8"), body: .data(data))
        default: break
        }
        if let name = asked.after("/assets/"), name.range(of: #"^[A-Za-z0-9_-][A-Za-z0-9._-]*\z"#, options: .regularExpression) != nil {
            return file("assets/" + name, type: Self.type(of: name) ?? "application/octet-stream")
        }
        // A name of the bundle, never a path on the disk.
        guard let name = asked.after(path + "/template/")?.removingPercentEncoding, let bytes = files[name] else { return nil }
        return Answer(headers: Self.headers(Self.type(of: name) ?? "application/octet-stream"), body: .data(bytes))
    }

    private func file(_ name: String, type: String, _ more: [String: String] = [:]) -> Answer? {
        let file = app.appendingPathComponent(name)
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return Answer(headers: Self.headers(type).merging(more) { $1 }, body: .file(file))
    }
    private static func headers(_ type: String) -> [String: String] { ["content-type": type, "x-content-type-options": "nosniff"] }
    private static func type(of name: String) -> String? { types[(name as NSString).pathExtension.lowercased()] }
}

private extension String {
    func after(_ prefix: String) -> String? { hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil }
}
