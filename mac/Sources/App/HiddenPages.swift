import AppKit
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

    init(status: Int, headers: [String: String], file: String) { (self.status, self.headers, body) = (status, headers, .file(file)) }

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

/// The body of a `PUT` a page sends: a picture for the book's picture cache.
struct HiddenPageUpload: Sendable {
    let data: Data
    let type: String
}

/// Answers a page's request, or throws to refuse it.
typealias HiddenPageLoad = @MainActor (String, HiddenPageUpload?) async throws -> HiddenPageResponse
/// The same, off the main thread: a page asks for some fifty files, and the main thread is busy when most pages are drawn, while a book or another sheet opens.
typealias HiddenPageAnswer = @Sendable (String, HiddenPageUpload?) async throws -> HiddenPageResponse

/// Why a job on a hidden page gave nothing, as the reply that says so.
struct HiddenPageFailure: LocalizedError {
    let reply: HiddenPageReply
    init(_ reply: HiddenPageReply) { self.reply = reply }
    var errorDescription: String? { reply.message ?? "The page gave no answer." }
}

/// Pages of the app's browser engine that are never shown, in which template code runs: for the document service, and for the app itself (`TemplatePages`). A
/// page reaches nothing but what `load` answers and the network origins it was opened with, and stays until it is
/// closed or a job on it ends in a timeout or a lost renderer.
@MainActor
protocol HiddenPageHost: AnyObject {
    /// The folder the service named in its `hello` reply: the only one a page is printed into.
    var printFolder: String? { get set }
    /// The sites that the open book may reach now, for pages of one. What is taken from them is closed to every page at once, also to one that is still being closed.
    var sites: ReachableSites? { get set }
    /// The first job runs as soon as the document arrives, before it has been read: a script waits for what it needs.
    func open(_ request: OpenHiddenPageRequest, load: @escaping HiddenPageLoad) async -> HiddenPageReply
    func evaluate(_ request: EvaluateHiddenPageRequest) async -> HiddenPageReply
    /// Prints a page opened for it to the PDF file the request names. Closing the page stops it, and leaves no file.
    func print(_ request: PrintHiddenPageRequest) async -> HiddenPageReply
    /// Also for a page not opened yet, which then never is.
    func close(_ page: String)
    /// A page the app drives itself, for a preview. It reaches what `load` answers, the network origins given here,
    /// and may store pictures. `answer` takes the place of `load` where there is one. Nil if none can be made.
    func openView(_ page: String, url: String, network: [String], viewport: CGSize, scale: Double,
                  load: @escaping HiddenPageLoad, answer: HiddenPageAnswer?) -> HiddenView?
    /// Closes every page at once: nothing waits for what they were doing.
    func closeAll()
    /// What each page did, for the window checks. Empty unless `IMAGEFLOW_TEST_CONTROL` is set.
    func record() async -> [String: Any]
}

/// A hidden page of the app's own: it is sent from one document to the next and pictured. A job that does not end
/// within its time closes the page, as does a cancelled one; nothing can be asked of it then.
@MainActor
protocol HiddenView: AnyObject {
    var isGone: Bool { get }
    /// Waits for the document the page was last sent to. Throws why it will not arrive.
    func loaded(timeout: Duration) async throws
    /// Sends the page to another document of its origin. False if it cannot go there, or is gone.
    func navigate(to url: String) -> Bool
    /// Gives the viewport another size, in points.
    func resize(_ size: CGSize)
    var viewport: CGSize { get }
    func evaluate(_ script: String, timeout: Duration) async -> HiddenPageReply
    /// A PNG of a rectangle of the page in CSS pixels, at `scale` times the device scale.
    func capture(_ rect: CGRect, scale: Double, timeout: Duration) async throws -> Data
    func close()
}

/// An editor engine that can present a book on the whole screen (BookPresentation.swift).
@MainActor
protocol PresentationProviding {
    /// The page at `url` in a view that fills a window, sharp on its screen. The rest is as for `EditorEngine.makeEditorView`, and `closeEditorView` closes it.
    func makePresentationView(frame: NSRect, url: String, renderURL: String, sites: ReachableSites, channel: PageChannel, server: @escaping EditorAnswer) -> NSView?
    /// The view has another size or is on another screen.
    func presentationMoved(_ view: NSView, scale: CGFloat)
}

/// An editor engine that can host hidden pages. The WebKit variant has none: the service renders itself there, and books are not opened as documents.
@MainActor
protocol HiddenPageProviding {
    func makeHiddenPages() -> HiddenPageHost
}
