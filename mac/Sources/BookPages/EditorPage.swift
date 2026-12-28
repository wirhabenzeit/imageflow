import Foundation

/// The live page of one window, around the frames that draw its book (`BookPageServer`): the editor app, the scripts that connect it to this one, and the
/// book as it is now. Nothing listens anywhere, and nobody else can ask.
public final class EditorPage: Sendable {
    public static let url = BookPageServer.editorOrigin + "/"
    /// The page that presents the book, from this spread on.
    public static func presentation(from spread: String) -> String {
        var url = URLComponents(string: url + "presentation")!
        url.queryItems = [URLQueryItem(name: "spread", value: spread)]
        return url.string!
    }
    /// `{ info }`: what the template declares, in the format of the book, as `TemplateInfo` of src/desktop.ts.
    public typealias Template = @Sendable () async throws -> Data

    private let server: BookPageServer, scope: String, template: Template
    /// Whether the page is the sheet alone (mac/web/sheet-editor.tsx) and not the editor app with everything but its sheet hidden.
    private let isSheetOnly: Bool

    public init(_ server: BookPageServer, scope: String, sheetOnly: Bool = false, template: @escaping Template) {
        (self.server, self.scope, self.template, isSheetOnly) = (server, scope, template, sheetOnly)
    }

    /// What the page and its frames ask for. Nil for an address of another host.
    public func answer(_ address: String, upload: BookPageServer.Upload? = nil) async -> BookPageServer.Answer? {
        guard let parts = URLComponents(string: address), parts.host == "editor" else { return await server.answer(address, upload: upload) }
        guard parts.scheme == "https", parts.port == nil, parts.user == nil, parts.password == nil else { return nil }
        guard upload == nil else { return BookPageServer.nothing(405) }
        let steps = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        switch steps {
        case [""]: return isSheetOnly ? Self.sheetPage : page(Self.scripts)
        case ["__imageflow", "sheet-editor.js"]: return server.file(server.app.appendingPathComponent("sheet-editor.js"), "text/javascript")
        case ["__imageflow", "sheet-editor.css"]: return server.file(server.app.appendingPathComponent("sheet-editor.css"), "text/css")
        case ["presentation"]: return page(Self.presentationScripts)
        case ["__imageflow", "channel.js"]: return server.file(server.app.appendingPathComponent("page-host.js"), "text/javascript")
        case ["__imageflow", "bridge.js"]: return server.file(server.app.appendingPathComponent("editor-bridge.js"), "text/javascript")
        case ["__imageflow", "presentation-bridge.js"]: return server.file(server.app.appendingPathComponent("presentation-bridge.js"), "text/javascript")
        case ["__imageflow", "live-editor.mjs"]: return server.file(server.app.appendingPathComponent("live-editor.mjs"), "text/javascript")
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

    /// `editorPolicy` of desktop/csp.ts. The two scripts in the page itself are the app's.
    private static let policy = "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; font-src 'self'; connect-src 'self'; img-src 'self' data: blob: "
        + "\(BookPageServer.origin); frame-src \(BookPageServer.origin); frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
    /// In front of every script of the editor app, which finds the way to this one there.
    private static let scripts = """
        <script src="/__imageflow/channel.js"></script>
            <script>window.__imageflowHost={"basePath":"/","without":["picker-components"]};</script>
            <script src="/__imageflow/bridge.js"></script>
            <script>window.__imageflowHost={embedded:true};</script>

        """
    /// The page of the sheet alone: its script brings the channel with it.
    private static let sheetPage = BookPageServer.answer(Data("""
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><title>ImageFlow</title><link rel="stylesheet" href="/__imageflow/sheet-editor.css"></head>
        <body><div id="root"></div><script src="/__imageflow/sheet-editor.js"></script></body></html>

        """.utf8), "text/html; charset=utf-8", ["cache-control": "no-store", "content-security-policy": policy])
    /// Of the page that only shows the book (src/PresentationWindow.tsx).
    private static let presentationScripts = """
        <script src="/__imageflow/channel.js"></script>
            <script src="/__imageflow/presentation-bridge.js"></script>

        """
    private func page(_ scripts: String) -> BookPageServer.Answer {
        guard var text = try? String(contentsOf: server.app.appendingPathComponent("index.html"), encoding: .utf8), let first = text.range(of: "<script") else { return BookPageServer.nothing(404) }
        text.insert(contentsOf: scripts, at: first.lowerBound)
        return BookPageServer.answer(Data(text.utf8), "text/html; charset=utf-8", ["cache-control": "no-store", "content-security-policy": Self.policy])
    }
}
