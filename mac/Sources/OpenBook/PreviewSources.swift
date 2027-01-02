import Foundation
import ImageFlowBookCore
import ImageFlowBookPages

public extension HiddenPageResponse {
    init(_ answer: PageAnswer) {
        switch answer.body {
        case .data(let data): self.init(status: answer.status, headers: answer.headers, body: data)
        case .file(let file): self.init(status: answer.status, headers: answer.headers, file: file.path)
        }
    }
}

/// Changes what the pages of a book are answered (the address, and the answer if there is one), for a host that tries them.
public typealias PageAnswerFilter = @Sendable (String, HiddenPageResponse?) -> HiddenPageResponse?

extension SwiftPages: PreviewSource {
    public var pages: HiddenPageHost { previews }
    public func prepare(_ page: String, _ url: String) async throws -> (url: String, network: [String]) {
        guard let id = RenderURL.revision(url), let book = server.book(id) else { throw EditorError("The book has changed since.") }
        return (url, sites.among(book.network))
    }
    public func load(_ page: String, _ url: String, _ upload: HiddenPageUpload?) async throws -> HiddenPageResponse { try await answer(url, upload) }
    public var answer: HiddenPageAnswer? { Self.answer(server, changing) }

    /// What a hidden page asks for.
    public func answer(_ url: String, _ upload: HiddenPageUpload? = nil) async throws -> HiddenPageResponse {
        let answer = Self.answer(server, changing)
        // Not on the main thread: it may read or write a file.
        return try await Task.detached(priority: .userInitiated) { try await answer(url, upload) }.value
    }
    private static func answer(_ server: BookPageServer, _ changing: PageAnswerFilter?) -> HiddenPageAnswer {
        { url, upload in
            let answer = await server.answer(url, upload: upload.map { .init(type: $0.type, body: $0.data) }).map(HiddenPageResponse.init)
            guard let response = changing.map({ $0(url, answer) }) ?? answer else { throw EditorError("The page has no such resource.") }
            return response
        }
    }
}
