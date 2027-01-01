import CoreGraphics
import Foundation
import ImageFlowBookPages
import ImageFlowPageChannel

/// An answer to a hidden page's request.
public struct HiddenPageResponse: Sendable {
    /// The bytes, or the file that holds them, which is read in pieces as the page takes it.
    public enum Body: Sendable {
        case data(Data)
        case file(String)
    }

    public let status: Int
    public let headers: [String: String]
    public let body: Body

    public init(status: Int, headers: [String: String], body: Data) {
        self.status = status
        self.headers = headers
        self.body = .data(body)
    }

    public init(status: Int, headers: [String: String], file: String) { (self.status, self.headers, body) = (status, headers, .file(file)) }

}

/// The body of a `PUT` a page sends: a picture for the book's picture cache.
public struct HiddenPageUpload: Sendable {
    public let data: Data
    public let type: String

    public init(data: Data, type: String) { (self.data, self.type) = (data, type) }
}

/// Answers a page's request, or throws to refuse it.
public typealias HiddenPageLoad = @MainActor (String, HiddenPageUpload?) async throws -> HiddenPageResponse
/// The same, off the main thread: a page asks for some fifty files, and the main thread is busy when most pages are drawn, while a book or another sheet opens.
public typealias HiddenPageAnswer = @Sendable (String, HiddenPageUpload?) async throws -> HiddenPageResponse

/// Why a job on a hidden page gave nothing, as the reply that says so.
public struct HiddenPageFailure: LocalizedError {
    public let reply: HiddenPageReply
    public init(_ reply: HiddenPageReply) { self.reply = reply }
    public var errorDescription: String? { reply.message ?? "The page gave no answer." }
}

/// Pages of the app's browser engine that are never shown, in which template code runs (`TemplatePages`). A
/// page reaches nothing but what `load` answers and the network origins it was opened with, and stays until it is
/// closed or a job on it ends in a timeout or a lost renderer.
@MainActor
public protocol HiddenPageHost: AnyObject, Sendable {
    /// The only folder a page is printed into.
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
public protocol HiddenView: AnyObject, Sendable {
    var isGone: Bool { get }
    /// Waits for the document the page was last sent to. Throws why it will not arrive.
    func loaded(timeout: Duration) async throws
    /// Sends the page to another document of its origin. False if it cannot go there, or is gone.
    func navigate(to url: String) -> Bool
    /// Gives the viewport another size, in points.
    func resize(_ size: CGSize)
    var viewport: CGSize { get }
    func evaluate(_ script: String, timeout: Duration) async -> HiddenPageReply
    /// A PNG (or JPEG when `jpegQuality` is in 1…100) of a rectangle of the page in CSS pixels, at `scale` times the device scale.
    func capture(_ rect: CGRect, scale: Double, jpegQuality: Int, timeout: Duration) async throws -> Data
    /// The part of the page as it paints it, which is much faster than a capture. Nil where it does not say what it paints.
    func paint(_ part: PagePart, timeout: Duration) async throws -> CGImage?
    func close()
}

extension HiddenView {
    public func paint(_ part: PagePart, timeout: Duration) async throws -> CGImage? { nil }
    public func capture(_ rect: CGRect, scale: Double, timeout: Duration) async throws -> Data {
        try await capture(rect, scale: scale, jpegQuality: 0, timeout: timeout)
    }
}

/// An editor engine that can host hidden pages.
@MainActor
public protocol HiddenPageProviding: Sendable {
    /// For what decides about a book or leaves the app: its checks, its print and the drawings for agents. Their pages are at `PageOrigins.current`.
    func makeHiddenPages() -> HiddenPageHost
    /// Where a template says what it declares. Its page is at `origins`.
    func makeDeclarationPages() -> HiddenPageHost
    /// Where the previews of a book are drawn, if that is another engine than the one for its checks and its print. Nil: there is one engine for all.
    func makePreviewPages() -> HiddenPageHost?
    /// Where the live page and the previews are.
    var origins: PageOrigins { get }
}
extension HiddenPageProviding {
    public func makeDeclarationPages() -> HiddenPageHost { makeHiddenPages() }
    public func makePreviewPages() -> HiddenPageHost? { nil }
    public var origins: PageOrigins { .current }
}
