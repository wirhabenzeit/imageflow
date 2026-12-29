import CoreGraphics
import Foundation
import ImageFlowOpenBook
import ImageFlowPageChannel
import WebKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Hidden pages in WebKit: `HiddenPageHost`, but for print. WebKit makes a PDF of its own layout, and what is printed is the embedded Chromium's.
@MainActor
public final class WebHiddenPages: HiddenPageHost {
    /// As the embedded Chromium's (`CEFHiddenPages`): more than a few for one answer are a fault, and those of previews neither use up nor lack the share of the others.
    private static let maxPages = 8, maxViews = 8

    public var printFolder: String?
    public var sites: ReachableSites?
    private var pages: [String: WebHiddenPage] = [:]
    /// Pages closed by name. A close can overtake its own open, which then must not make the page.
    private var closed: Set<String> = []
    private var stopped = false
    private let stage: WebStage
    /// `stage`: that of the scene, or the window, whose book these pages draw.
    public init(on stage: WebStage) { self.stage = stage }
    /// Whether the WebKit of this system can keep the code of a template from the network at all.
    public static var isAvailable: Bool { WebPages.isClosed }

    public func open(_ request: OpenHiddenPageRequest, load: @escaping HiddenPageLoad) async -> HiddenPageReply {
        let id = request.page
        if stopped || closed.contains(id) { return .closed }
        guard request.print != true else { return .failed("WebKit prints no book.") }
        guard pages[id] == nil else { return .failed("A page of this name is open.") }
        guard pages.values.filter({ !$0.isView }).count < Self.maxPages else { return .failed("Too many hidden pages are open.") }
        guard let rule = HiddenPageRule(url: request.url, network: request.network ?? [], sites: sites, appSchemes: WebSchemes.names) else { return .failed("No hidden page is made for this address.") }
        let limits = HiddenPageLimits(timeoutMs: request.timeoutMs, maxLength: request.maxLength), began = ContinuousClock.now
        guard let page = make(id, rule, CGSize(width: 1200, height: 900), scale: 1, maxRequests: HiddenPageRule.requestLimit(request.maxRequests), isView: false, { try await load($0, $1) }) else { return .closed }
        do { try await page.loaded(timeout: limits.timeout) } catch { return (error as? HiddenPageFailure)?.reply ?? .failed(error.localizedDescription) }
        return await page.evaluate(request.script, timeout: limits.timeout - began.duration(to: .now), maxLength: limits.maxLength)
    }
    public func evaluate(_ request: EvaluateHiddenPageRequest) async -> HiddenPageReply {
        guard let page = pages[request.page] else { return .closed }
        guard page.isLoaded else { return .failed("The page has not loaded.") }
        let limits = HiddenPageLimits(timeoutMs: request.timeoutMs, maxLength: request.maxLength)
        return await page.evaluate(request.script, timeout: limits.timeout, maxLength: limits.maxLength)
    }
    public func print(_ request: PrintHiddenPageRequest) async -> HiddenPageReply { .failed("WebKit prints no book.") }
    public func openView(_ id: String, url: String, network: [String], viewport: CGSize, scale: Double, load: @escaping HiddenPageLoad, answer: HiddenPageAnswer?) -> HiddenView? {
        guard !stopped, !closed.contains(id), pages[id] == nil, pages.values.filter(\.isView).count < Self.maxViews,
              let rule = HiddenPageRule(url: url, network: network, sites: sites, storesPictures: true, appSchemes: WebSchemes.names) else { return nil }
        // As many as a book's render asks for (`CEFHiddenPages.openView`).
        return make(id, rule, viewport, scale: scale, maxRequests: HiddenPageRule.requestLimit(100_000), isView: true, answer ?? { try await load($0, $1) })
    }
    private func make(_ id: String, _ rule: HiddenPageRule, _ size: CGSize, scale: Double, maxRequests: Int, isView: Bool, _ answer: @escaping WebAnswer) -> WebHiddenPage? {
        guard stage.isOpen else { return nil }
        let page = WebHiddenPage(rule, size, scale: scale, maxRequests: maxRequests, isView: isView, on: stage, answer) { [weak self] in self?.close(id) }
        pages[id] = page
        sites?.follow { [weak page] in
            guard let page, !page.isGone else { return false }
            page.gate.follow()
            return true
        }
        return page
    }
    public func close(_ id: String) {
        closed.insert(id)
        pages.removeValue(forKey: id)?.end(.closed)
    }
    public func closeAll() {
        stopped = true
        for id in Array(pages.keys) { close(id) }
    }
    public func record() async -> [String: Any] { ["pages": pages.map { ["page": $0.key, "url": $0.value.web.url?.absoluteString ?? "", "open": true] }] }
}

/// One of them. A job that does not end within its time closes the page, and so does a cancelled one.
@MainActor
final class WebHiddenPage: NSObject, HiddenView, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView, isView: Bool
    private(set) var gate: WebGate!
    private let rule: HiddenPageRule, scale: Double, onEnd: () -> Void
    private var starting: Task<Void, Never>?
    /// Nil once the document has arrived, or why it never will. A new one for each document.
    private var arrival = HiddenPageJob<HiddenPageReply?>()
    private(set) var isLoaded = false
    private var gone: HiddenPageReply?
    private var jobs: [UUID: @MainActor (HiddenPageReply) -> Void] = [:]
    private final class Count { var left: Int; init(_ left: Int) { self.left = left } }
    private let maxRequests: Int, requests: Count

    init(_ rule: HiddenPageRule, _ size: CGSize, scale: Double, maxRequests: Int, isView: Bool, on stage: WebStage, _ answer: @escaping WebAnswer, onEnd: @escaping () -> Void) {
        (self.rule, self.scale, self.isView, self.onEnd, self.maxRequests) = (rule, scale, isView, onEnd, maxRequests)
        let requests = Count(maxRequests)
        self.requests = requests
        let schemes = WebSchemes(mayAsk: { requests.left -= 1; return requests.left >= 0 }) { url, upload in
            guard rule.access(url, method: upload == nil ? "GET" : "PUT") == .own else { return nil }
            return try await answer(url, upload)
        }
        web = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: WebPages.configuration(schemes))
        super.init()
        gate = WebGate(web.configuration.userContentController) { rule.reachable }
        web.navigationDelegate = self
        web.uiDelegate = self
        stage.add(web)
        starting = Task { [weak self] in
            do { try await self?.gate.close() } catch { self?.end(.failed(error.localizedDescription)); return }
            guard let self, self.gone == nil else { return }
            self.starting = nil
            self.load(self.waitingURL ?? rule.url)
        }
    }
    /// Asked for before the first document could be loaded.
    private var waitingURL: String?
    private func load(_ url: String) {
        guard let address = URL(string: url) else { return end(.failed("The page has no address.")) }
        web.load(URLRequest(url: address))
    }

    var isGone: Bool { gone != nil }
    var viewport: CGSize { web.frame.size }
    func resize(_ size: CGSize) { if !isGone { web.setFrameSize(size) } }
    func navigate(to url: String) -> Bool {
        guard !isGone, rule.expect(url) else { return false }
        (isLoaded, arrival, requests.left) = (false, HiddenPageJob(), maxRequests)
        if starting != nil { waitingURL = url } else { load(url) }
        return true
    }

    private func run<Value: Sendable>(_ timeout: Duration, _ work: @escaping @MainActor () async -> Result<Value, HiddenPageFailure>) async -> Result<Value, HiddenPageFailure> {
        if let gone { return .failure(HiddenPageFailure(gone)) }
        let job = HiddenPageJob<Result<Value, HiddenPageFailure>>(), key = UUID()
        jobs[key] = { job.settle(.failure(HiddenPageFailure($0))) }
        let working = Task { job.settle(await work()) }
        let result = await job.value(within: timeout, expired: .failure(HiddenPageFailure(.timedOut)), cancelled: .failure(HiddenPageFailure(.closed)))
        working.cancel()
        jobs[key] = nil
        if case .failure(let failure) = result, let kind = failure.reply.failure, ["timeout", "crashed", "closed"].contains(kind) { onEnd() }
        return result
    }
    func loaded(timeout: Duration) async throws {
        let arrival = arrival
        let result: Result<Bool, HiddenPageFailure> = await run(timeout) { (await arrival.value(cancelled: .closed)).map { .failure(HiddenPageFailure($0)) } ?? .success(true) }
        _ = try result.get()
    }
    func evaluate(_ script: String, timeout: Duration) async -> HiddenPageReply { await evaluate(script, timeout: timeout, maxLength: 32 << 20) }
    func evaluate(_ script: String, timeout: Duration, maxLength: Int) async -> HiddenPageReply {
        let web = web
        let result: Result<HiddenPageReply, HiddenPageFailure> = await run(timeout) {
            do {
                switch try await web.callAsyncJavaScript("return await " + HiddenPageEvaluation.wrap(script, maxLength: maxLength), arguments: [:], in: nil, contentWorld: .page) {
                case let text as String: return .success(text.utf16.count <= maxLength ? HiddenPageReply(value: text) : .tooLarge)
                case is NSNumber: return .success(.tooLarge)
                case let thrown as [String: Any]: return .success(.failed(String((thrown["error"] as? String ?? "The script failed.").prefix(2000))))
                default: return .success(.failed("The page gave no text."))
                }
            } catch { return .success(.failed(WebPages.words(error))) }
        }
        return switch result { case .success(let reply): reply; case .failure(let failure): failure.reply }
    }
    func capture(_ rect: CGRect, scale: Double, jpegQuality: Int, timeout: Duration) async throws -> Data {
        let web = web, width = Int((rect.width * scale * self.scale).rounded())
        let result: Result<Data, HiddenPageFailure> = await run(timeout) {
            do { return .success(try await WebPages.picture(of: web, rect, width: width, jpegQuality: jpegQuality)) } catch { return .failure(HiddenPageFailure(.failed(error.localizedDescription))) }
        }
        return try result.get()
    }
    /// The host forgets it as well.
    func close() { onEnd() }
    func end(_ why: HiddenPageReply) {
        guard gone == nil else { return }
        gone = why
        starting?.cancel()
        arrival.settle(why)
        for tell in jobs.values { tell(why) }
        web.stopLoading()
        web.navigationDelegate = nil
        web.removeFromSuperview()
    }
    private func lost(_ kind: String, _ message: String) {
        end(HiddenPageReply(failure: kind, message: message))
        onEnd()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        isLoaded = true
        arrival.settle(nil)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        // One that another took the place of.
        if (error as NSError).code != NSURLErrorCancelled { lost("failed", error.localizedDescription) }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { lost("crashed", "The page's renderer ended.") }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let frame = action.targetFrame, !action.shouldPerformDownload else { return .cancel }
        return rule.mayNavigate(action.request.url?.absoluteString ?? "", isMainFrame: frame.isMainFrame) ? .allow : .cancel
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy { response.canShowMIMEType ? .allow : .cancel }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }
}

#if os(macOS)
/// Never on the screen, and says that it is: WebKit gives a page that nobody can see no frames (`requestAnimationFrame`), and what draws in them, as a map does, would never be done.
private final class Backstage: NSWindow {
    /// Only while it has a page: AppKit counts the windows of the app, say when its icon in the Dock is clicked.
    override var isVisible: Bool { contentView?.subviews.isEmpty == false }
    override var occlusionState: NSWindow.OcclusionState { .visible }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
#endif

/// Where hidden pages are: WebKit pictures nothing that is in no window. Each scene of an iPad app, and each book of the Mac app, has one of its own and hands it to its pages, so
/// that they come and go with what they are drawn for. Nothing here is the whole app's.
@MainActor
public final class WebStage {
    #if os(macOS)
    private let window: NSWindow
    public init() {
        window = Backstage(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 900), styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
    }
    var isOpen: Bool { true }
    func add(_ web: WKWebView) { window.contentView?.addSubview(web) }
    #else
    /// The scene's: its pages lie behind all that it shows.
    private weak var view: UIView?
    /// `view`: one that is in the window of the scene for as long as the book is shown. The scene closes the pages with `closeAll` when it goes.
    public init(behind view: UIView) { self.view = view }
    /// Not once the scene is gone, or before it is there: a page would wait for ever.
    var isOpen: Bool { view?.window != nil }
    func add(_ web: WKWebView) { view?.insertSubview(web, at: 0) }
    #endif
}
#if os(iOS)
private extension WKWebView { func setFrameSize(_ size: CGSize) { frame.size = size } }
#endif
