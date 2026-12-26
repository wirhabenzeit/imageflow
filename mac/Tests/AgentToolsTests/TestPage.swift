import Foundation
import ImageFlowAgentTools
import ImageFlowBook
import ImageFlowBookCore

/// Pages that say of a book what a test tells them to.
final class TestPage: @unchecked Sendable {
    struct Drawn { let page: CheckPage, project: JObject, fixture: JObject? }
    private let lock = NSLock()
    private var all: [Drawn] = []
    /// What was drawn, in order.
    var drawn: [Drawn] { lock.withLock { all } }
    var looks = 1
    private let answer: @Sendable (Drawn) throws -> CheckDrawing
    init(_ answer: @escaping @Sendable (Drawn) throws -> CheckDrawing) { self.answer = answer }

    func book(_ book: BookSnapshot, _ fixture: Data?) -> any DrawnBook { Book(host: self, project: book.project, fixture: fixture) }
    private struct Book: DrawnBook {
        let host: TestPage, project: Data, fixture: Data?
        var sources: Data { Data("{}".utf8) }
        var sourceMap: Data? { nil }
        func draw(_ page: CheckPage) async throws -> CheckDrawing {
            let drawn = Drawn(page: page, project: try JSONParser.parse(project).object!, fixture: try fixture.flatMap { try JSONParser.parse($0).object })
            host.lock.withLock { host.all.append(drawn) }
            return try host.answer(drawn)
        }
        func end() async {}
    }
}
