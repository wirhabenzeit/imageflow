import Foundation

/// An answer to a hidden page's request.
struct HiddenPageResponse: Sendable {
    /// The bytes, or the file that holds them, which is read in pieces as the page takes it.
    enum Body: Sendable {
        case data(Data)
        case file(String)
    }

    let status: Int
    let headers: [String: String]
    let body: Body

    init(status: Int, headers: [String: String], body: Data) {
        self.status = status
        self.headers = headers
        self.body = .data(body)
    }

    /// The service's answer. Not for the main thread: an inline body is decoded.
    init(_ resource: PageResource) throws {
        status = resource.status
        headers = resource.headers
        if let path = resource.path {
            body = .file(path)
        } else if let data = resource.body.flatMap({ Data(base64Encoded: $0) }) {
            body = .data(data)
        } else {
            throw ServiceFailure(message: "The document service sent a page resource without a body.")
        }
    }
}

/// Answers a page's request, or throws to refuse it.
typealias HiddenPageLoad = @MainActor (String) async throws -> HiddenPageResponse

/// Pages of the app's browser engine that are never shown, which the document service has template code run in. A
/// page reaches nothing but what `load` answers and the network origins it was opened with, and stays until it is
/// closed or a job on it ends in a timeout or a lost renderer.
@MainActor
protocol HiddenPageHost: AnyObject {
    /// The folder the service named in its `hello` reply: the only one a page is printed into.
    var printFolder: String? { get set }
    /// The first job runs as soon as the document arrives, before it has been read: a script waits for what it needs.
    func open(_ request: OpenHiddenPageRequest, load: @escaping HiddenPageLoad) async -> HiddenPageReply
    func evaluate(_ request: EvaluateHiddenPageRequest) async -> HiddenPageReply
    /// Prints a page opened for it to the PDF file the request names. Closing the page stops it, and leaves no file.
    func print(_ request: PrintHiddenPageRequest) async -> HiddenPageReply
    /// Also for a page not opened yet, which then never is.
    func close(_ page: String)
    /// Closes every page at once: nothing waits for what they were doing.
    func closeAll()
    /// What each page did, for the window checks. Empty unless `IMAGEFLOW_TEST_CONTROL` is set.
    func record() async -> [String: Any]
}

/// An editor engine that can host hidden pages. The WebKit variant has none: the service renders itself there.
@MainActor
protocol HiddenPageProviding {
    func makeHiddenPages() -> HiddenPageHost
}
