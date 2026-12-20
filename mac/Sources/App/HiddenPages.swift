import Foundation

/// An answer to a hidden page's request.
struct HiddenPageResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data

    init(status: Int, headers: [String: String], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    /// The service's answer, its file read or its body decoded. Not for the main thread: either can be large.
    init(_ resource: PageResource) throws {
        if let path = resource.path {
            self.init(status: resource.status, headers: resource.headers, body: try Data(contentsOf: URL(fileURLWithPath: path)))
        } else if let body = resource.body.flatMap({ Data(base64Encoded: $0) }) {
            self.init(status: resource.status, headers: resource.headers, body: body)
        } else {
            throw ServiceFailure(message: "The document service sent a page resource without a body.")
        }
    }
}

/// Answers a page's request, or throws to refuse it.
typealias HiddenPageLoad = @MainActor (String) async throws -> HiddenPageResponse

/// Pages of the app's browser engine that are never shown, which the document service has template code run in. A
/// page reaches nothing but what `load` answers, and stays until it is closed or a job on it ends in a timeout or a
/// lost renderer.
@MainActor
protocol HiddenPageHost: AnyObject {
    /// The first job runs as soon as the document arrives, before it has been read: a script waits for what it needs.
    func open(_ request: OpenHiddenPageRequest, load: @escaping HiddenPageLoad) async -> HiddenPageReply
    func evaluate(_ request: EvaluateHiddenPageRequest) async -> HiddenPageReply
    /// Also for a page not opened yet, which then never is.
    func close(_ page: String)
    /// Closes every page at once: nothing waits for what they were doing.
    func closeAll()
    /// What each page did, for the window checks. Empty unless `IMAGEFLOW_TEST_CONTROL` is set.
    func record() async -> [String: Any]
}

/// An editor engine that can host hidden pages. The WebKit variant has none: the service reads templates itself there.
@MainActor
protocol HiddenPageProviding {
    func makeHiddenPages() -> HiddenPageHost
}
