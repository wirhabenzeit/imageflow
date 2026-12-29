import Foundation

/// The pages of one window, around the frames that draw its book (`BookPageServer`): the sheet that is edited (mac/web/sheet-editor.tsx), the presentation, and the
/// book as it is now. Nothing listens anywhere, and nobody else can ask.
public final class EditorPage: Sendable {
    public static let url = BookPageServer.editorOrigin + "/"
    public static func url(at origins: PageOrigins) -> String { origins.editor + "/" }
    /// The page that presents the book, from this spread on.
    public static func presentation(from spread: String, origins: PageOrigins = .current) -> String {
        var url = URLComponents(string: origins.editor + "/presentation")!
        url.queryItems = [URLQueryItem(name: "spread", value: spread)]
        return url.string!
    }
    /// `{ info }`: what the template declares, in the format of the book, as `TemplateInfo` of src/desktop.ts.
    public typealias Template = @Sendable () async throws -> Data

    private let server: BookPageServer, scope: String, template: Template
    private let policy: String

    public init(_ server: BookPageServer, scope: String, template: @escaping Template) {
        (self.server, self.scope, self.template, policy) = (server, scope, template, Self.policy(render: server.origins.render))
    }

    /// What the page and its frames ask for. Nil for an address of another host.
    public func answer(_ address: String, upload: BookPageServer.Upload? = nil) async -> BookPageServer.Answer? {
        guard let parts = URLComponents(string: address), PageOrigins.has(server.origins.editor, parts) else { return await server.answer(address, upload: upload) }
        guard upload == nil else { return BookPageServer.nothing(405) }
        let steps = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        switch steps {
        case [""]: return sheetPage
        case ["__imageflow", "sheet-editor.js"]: return server.file(server.app.appendingPathComponent("sheet-editor.js"), "text/javascript")
        case ["__imageflow", "sheet-editor.css"]: return server.file(server.app.appendingPathComponent("sheet-editor.css"), "text/css")
        case ["presentation"]: return presentationPage
        case ["__imageflow", "presentation-bridge.js"]: return server.file(server.app.appendingPathComponent("presentation-bridge.js"), "text/javascript")
        case ["__imageflow", "project"]:
            guard let book = await server.waiting(for: { server.newest(of: scope) }) else { return Self.failure("The editor has no open book.") }
            return Self.json(book.summary)
        case ["__imageflow", "template"]:
            do { return Self.json(try await template()) } catch { return Self.failure(error.localizedDescription) }
        default: break
        }
        if steps.count == 2, steps[0] == "assets" { return server.asset(steps[1]) }
        if steps.count == 3, steps[0] == "__imageflow", steps[1] == "data", let book = await server.waiting(for: { server.book(steps[2]) }), book.scope == scope { return Self.json(book.data) }
        return BookPageServer.nothing(404)
    }

    private static func json(_ data: Data, status: Int = 200) -> BookPageServer.Answer {
        BookPageServer.answer(data, "application/json; charset=utf-8", ["cache-control": "no-store"], status: status)
    }
    private static func failure(_ message: String) -> BookPageServer.Answer { json((try? JSONEncoder().encode(["error": message])) ?? Data("{}".utf8), status: 500) }

    /// `editorPolicy` of desktop/csp.ts.
    private static func policy(render: String) -> String {
        "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; connect-src 'self'; img-src 'self' data: blob: "
            + "\(render); frame-src \(render); frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
    }
    /// The sheet that is edited: its script brings the channel to the app with it.
    private var sheetPage: BookPageServer.Answer {
        BookPageServer.answer(Data(Self.sheet.utf8), "text/html; charset=utf-8", ["cache-control": "no-store", "content-security-policy": policy])
    }
    private static let sheet = """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><title>ImageFlow</title><link rel="stylesheet" href="/__imageflow/sheet-editor.css"></head>
        <body><div id="root"></div><script src="/__imageflow/sheet-editor.js"></script></body></html>

        """
    /// The renderer app at its presentation (src/PresentationWindow.tsx), behind the script with its way to the app.
    private var presentationPage: BookPageServer.Answer {
        guard var text = try? String(contentsOf: server.app.appendingPathComponent("index.html"), encoding: .utf8), let first = text.range(of: "<script") else { return BookPageServer.nothing(404) }
        text.insert(contentsOf: "<script src=\"/__imageflow/presentation-bridge.js\"></script>\n    ", at: first.lowerBound)
        return BookPageServer.answer(Data(text.utf8), "text/html; charset=utf-8", ["cache-control": "no-store", "content-security-policy": policy])
    }
}
