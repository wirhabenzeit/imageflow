import Foundation
import ImageFlowBookPages

enum RenderURL {
    /// The book in a render URL (`/render/<id>?…`).
    static func revision(_ string: String) -> String? {
        guard let url = URL(string: string), let range = url.path.range(of: "/render/") else { return nil }
        return url.path[range.upperBound...].split(separator: "/").first.map(String.init)
    }

    /// The spread ID in a render URL's `spread` query item.
    static func spread(_ string: String) -> String? {
        URLComponents(string: string)?.queryItems?.first { $0.name == "spread" }?.value
    }
}

extension HiddenPageResponse {
    init(_ answer: BookPageServer.Answer) {
        switch answer.body {
        case .data(let data): self.init(status: answer.status, headers: answer.headers, body: data)
        case .file(let file): self.init(status: answer.status, headers: answer.headers, file: file.path)
        }
    }
}

extension SwiftPages: PreviewSource {
    var pages: HiddenPageHost { host }
    func network(of url: String) throws -> [String] {
        guard let id = RenderURL.revision(url), let book = server.book(id) else { throw EditorError("The book has changed since.") }
        return sites.among(book.network)
    }
    var answer: HiddenPageAnswer { Self.answer(server) }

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
