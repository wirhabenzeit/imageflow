import Foundation
import ImageFlowTemplateCompiler

/// The page that runs a compiled template to learn what it declares: `view=declarations` of src/render.tsx, in the built editor app. Nothing serves it: each of
/// its requests is answered here, from that app and the one template, and all others are refused. It is given no photo, text or file of the book, and draws nothing.
public struct DeclarationsPage: Sendable {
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
    public init?(bundle file: URL, app: URL, templateID: String, format: String? = nil, origin: String = PageOrigins.current.render) {
        guard let encoded = try? Data(contentsOf: file), let bundle = TemplateBundle(encoded: encoded) else { return nil }
        self.init(bundle, name: file.deletingPathExtension().lastPathComponent, app: app, templateID: templateID, format: format, origin: origin)
    }

    /// `name` is part of the addresses that a template may put into its declarations: the same one for the same bundle.
    init?(_ bundle: TemplateBundle, name: String, app: URL, templateID: String, format: String? = nil, origin: String = PageOrigins.current.render) {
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
    public func answer(_ address: String) -> PageAnswer? {
        guard let parts = URLComponents(string: address), parts.scheme?.lowercased() == scheme, parts.host?.lowercased() == host, parts.port == nil, parts.user == nil, parts.password == nil else { return nil }
        let asked = parts.percentEncodedPath
        switch asked {
        // Declarations need no network.
        case path: return .document(in: app, policy: PageAnswer.policy())
        case path + "/data": return PageAnswer(data, "application/json; charset=utf-8")
        default: break
        }
        if let name = asked.after("/assets/") { return .asset(name, in: app) }
        // A name of the bundle, never a path on the disk.
        guard let name = asked.after(path + "/template/")?.removingPercentEncoding, let bytes = files[name] else { return nil }
        return PageAnswer(bytes, PageAnswer.type(of: name))
    }
}

private extension String {
    func after(_ prefix: String) -> String? { hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil }
}
