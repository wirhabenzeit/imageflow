import Foundation

/// The pages of one window, around the frames that draw its book (`BookPageServer`): the sheet that is edited (mac/web/editor.tsx), the presentation, and the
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
    /// `{ info }`: what the template declares, in the format of the book, as `TemplateInfo` of src/template-info.ts.
    public typealias Template = @Sendable () async throws -> Data

    private let server: BookPageServer, scope: String, template: Template
    private let policy: String

    public init(_ server: BookPageServer, scope: String, template: @escaping Template) {
        (self.server, self.scope, self.template, policy) = (server, scope, template, Self.policy(render: server.origins.render))
    }

    /// What the page and its frames ask for. Nil for an address of another host.
    public func answer(_ address: String, upload: BookPageServer.Upload? = nil) async -> PageAnswer? {
        guard let parts = URLComponents(string: address), PageOrigins.has(server.origins.editor, parts) else { return await server.answer(address, upload: upload) }
        guard upload == nil else { return .nothing(405) }
        let steps = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        switch steps {
        case [""]: return document(.editor)
        case ["presentation"]: return document(.presentation)
        case ["__imageflow", "project"]:
            guard let book = await server.waiting(for: { server.newest(of: scope) }) else { return Self.failure("The editor has no open book.") }
            return Self.json(book.summary)
        case ["__imageflow", "template"]:
            do { return Self.json(try await template()) } catch { return Self.failure(error.localizedDescription) }
        default: break
        }
        if steps.count == 2, steps[0] == "assets" { return server.asset(steps[1]) }
        if steps.count == 3, steps[0] == "__imageflow", steps[1] == "data", let book = await server.waiting(for: { server.book(steps[2]) }), book.scope == scope { return Self.json(book.data) }
        return .nothing(404)
    }

    private static func json(_ data: Data, status: Int = 200) -> PageAnswer {
        PageAnswer(data, "application/json; charset=utf-8", ["cache-control": "no-store"], status: status)
    }
    private static func failure(_ message: String) -> PageAnswer { json((try? JSONEncoder().encode(["error": message])) ?? Data("{}".utf8), status: 500) }

    /// The content security policy of the editor's page: it runs no code but the app's.
    private static func policy(render: String) -> String {
        "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; connect-src 'self'; img-src 'self' data: blob: "
            + "\(render); frame-src \(render); frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
    }
    private func document(_ page: BuiltPage) -> PageAnswer { PageAnswer.document(page, in: server.app, policy: policy, ["cache-control": "no-store"]) ?? .nothing(404) }
}
