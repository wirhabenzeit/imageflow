import Foundation
import ImageFlowBookPages

extension HiddenPageResponse {
    init(_ answer: BookPageServer.Answer) {
        switch answer.body {
        case .data(let data): self.init(status: answer.status, headers: answer.headers, body: data)
        case .file(let file): self.init(status: answer.status, headers: answer.headers, file: file.path)
        }
    }
}

extension SwiftPages: PreviewSource {
    var pages: HiddenPageHost? { host }
    var session: (base: URL, cookieName: String, secret: String)? { nil }
    func prepare(_ page: String, _ url: String) async throws -> (url: String, network: [String]) {
        guard let id = ServiceURL.revision(url), let book = server.book(id) else { throw EditorError("The book has changed since.") }
        return (url, sites.among(book.network))
    }
    func load(_ page: String, _ url: String, _ upload: HiddenPageUpload?) async throws -> HiddenPageResponse { try await answer(url, upload) }
    var answer: HiddenPageAnswer? { Self.answer(server) }
    func release(_ page: String) {}

    /// What a hidden page asks for.
    func answer(_ url: String, _ upload: HiddenPageUpload? = nil) async throws -> HiddenPageResponse {
        let answer = Self.answer(server)
        // Not on the main thread: it may read or write a file.
        return try await Task.detached(priority: .userInitiated) { try await answer(url, upload) }.value
    }
    private static func answer(_ server: BookPageServer) -> HiddenPageAnswer {
        { url, upload in
            let answer = await server.answer(url, upload: upload.map { .init(type: $0.type, body: $0.data) })
            guard let response = TestPages.changed(url, answer.map(HiddenPageResponse.init)) else { throw EditorError("The page has no such resource.") }
            return response
        }
    }
}

/// The previews of a book that the document service has.
@MainActor
final class ServicePreviews: PreviewSource {
    private let service: DocumentService
    let session: (base: URL, cookieName: String, secret: String)?
    init(_ service: DocumentService, _ session: (base: URL, cookieName: String, secret: String)) { (self.service, self.session) = (service, session) }

    var pages: HiddenPageHost? { service.pages }
    func prepare(_ page: String, _ url: String) async throws -> (url: String, network: [String]) {
        let preview = try await service.ask(PreparePreviewRequest(page: page, url: url))
        return (preview.url, preview.network)
    }
    func load(_ page: String, _ url: String, _ upload: HiddenPageUpload?) async throws -> HiddenPageResponse { try await service.resource(page: page, url: url, upload: upload) }
    var answer: HiddenPageAnswer? { nil }
    func release(_ page: String) { service.send(ReleasePreviewRequest(page: page)) { _ in } }
}

/// What a check changes of the pages of a book (mac/checks/template-trust.mjs): they come without their security policies, and with the script in the file `IMAGEFLOW_TEST_PROBE`
/// for their workers, so that only the app's own filter is left to refuse something.
enum TestPages {
    private static let probe: String? = {
        let environment = ProcessInfo.processInfo.environment
        return environment["IMAGEFLOW_TEST_CONTROL"] == "1" ? environment["IMAGEFLOW_TEST_PROBE"] : nil
    }()
    static func changed(_ url: String, _ response: HiddenPageResponse?) -> HiddenPageResponse? {
        guard let probe else { return response }
        if url.contains("/template/probe.js?") { return HiddenPageResponse(status: 200, headers: ["content-type": "text/javascript"], file: probe) }
        guard let response else { return nil }
        let headers = response.headers.filter { $0.key != "content-security-policy" }
        switch response.body {
        case .data(let data): return HiddenPageResponse(status: response.status, headers: headers, body: data)
        case .file(let file): return HiddenPageResponse(status: response.status, headers: headers, file: file)
        }
    }
}
