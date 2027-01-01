import Foundation
import ImageFlowAgentTools
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookPages
import ImageFlowTemplateCompiler

/// Pages that say of a book what a test tells them to. They are given it as those of a window are, by `PageBook`: `project` is what the code of the pages reads.
final class TestPage: @unchecked Sendable {
    struct Drawn { let page: CheckPage, project: JObject, fixture: JObject? }
    private let lock = NSLock()
    private var all: [Drawn] = []
    /// What was drawn, in order.
    var drawn: [Drawn] { lock.withLock { all } }
    var looks = 1
    /// Before a page is drawn.
    var meanwhile: (@Sendable () async -> Void)?
    private let answer: @Sendable (Drawn) throws -> CheckDrawing
    init(_ answer: @escaping @Sendable (Drawn) throws -> CheckDrawing) { self.answer = answer }

    func answer(to drawn: Drawn) throws -> CheckDrawing { try answer(drawn) }
    func book(_ book: BookSnapshot, _ fixture: Data?) -> any DrawnBook { Book(host: self, book: book, fixture: fixture) }
    private struct Book: DrawnBook {
        let host: TestPage, book: BookSnapshot, fixture: Data?
        var sources: Data { Data("{}".utf8) }
        var sourceMap: Data? { nil }
        func draw(_ page: CheckPage) async throws -> CheckDrawing {
            await host.meanwhile?()
            let template = PageTemplate(TemplateBundle(files: ["template.js": Data()], urls: [:], pictureScopes: [:], warnings: []), hash: nil)
            var content = PageContent(book: book, pictures: [:], linked: [:], template: template, network: [], sheets: [], number: 0)
            (content.isForCheck, content.fixture) = (true, fixture)
            let told = try JSONParser.parse(PageBook(content, id: "check", scope: "test", files: OwnFiles()).data).object!
            let drawn = Drawn(page: page, project: told.object("project")!, fixture: told.object("fixture"))
            host.lock.withLock { host.all.append(drawn) }
            return try host.answer(drawn)
        }
        func end() async {}
    }
}
