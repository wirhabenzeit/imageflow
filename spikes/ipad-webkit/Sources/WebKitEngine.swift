// What an iPad engine has to provide in place of CEF: the app's own schemes, the page channel, navigation, and a wall around the network.
import ImageFlowAppSupport
import ImageFlowBookPages
import ImageFlowOpenBook
import ImageFlowPageChannel
import WebKit
#if os(macOS)
import AppKit
typealias PlatformView = NSView
#else
import UIKit
typealias PlatformView = UIView
#endif

typealias Answer = @Sendable (_ url: String, _ upload: HiddenPageUpload?) async throws -> HiddenPageResponse?

/// `imageflow-render:` and `imageflow-editor:`, answered off the main thread. WebKit raises an exception for a word about a task it has stopped, so
/// every word is said on the main thread, after a look whether the task still runs.
@MainActor
final class SchemeHandler: NSObject, WKURLSchemeHandler {
    struct Entry: Codable { var url: String, method: String, status: Int, bytes: Int, uploaded: Int }
    private let answer: Answer
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]
    private(set) var log: [Entry] = []
    /// Of all handlers, with how long each answer took and how long it waited for the main thread.
    static var all: [(at: Date, url: String, bytes: Int, took: Double)] = []
    private(set) var stopped = 0
    /// For the bench: another answer in place of one, off the main thread. A photo made small, say.
    static var instead: (@Sendable (_ url: String, _ type: String?, _ data: Data) -> Data)?
    init(_ answer: @escaping Answer) { self.answer = answer }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task), request = task.request, url = request.url!
        let method = request.httpMethod ?? "GET"
        // A page of a template has an origin of its own (spikes/webkit-isolation), as in mac/Sources/WebPages/WebSchemes.swift.
        let isOfTemplate = url.scheme == "imageflow-render", shared = ["access-control-allow-origin": "*"]
        if method == "OPTIONS" {
            task.didReceive(HTTPURLResponse(url: url, statusCode: 204, httpVersion: "HTTP/1.1", headerFields: shared.merging(["access-control-allow-methods": "GET, PUT", "access-control-allow-headers": "content-type"]) { $1 })!)
            return task.didFinish()
        }
        let upload = method == "PUT" ? HiddenPageUpload(data: Self.body(of: request), type: request.value(forHTTPHeaderField: "content-type") ?? "") : nil
        let begun = Date()
        running[id] = Task { [answer, instead = Self.instead] in
            let made = await Task.detached(priority: .userInitiated) { () -> (HTTPURLResponse, Data)? in
                guard let response = try? await answer(url.absoluteString, upload) else { return nil }
                var data: Data
                switch response.body {
                case .data(let bytes): data = bytes
                case .file(let path): data = (try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)) ?? Data()
                }
                if let instead { data = instead(url.absoluteString, response.headers.first { $0.key.lowercased() == "content-type" }?.value, data) }
                var headers = response.headers
                headers["content-length"] = String(data.count)
                if isOfTemplate {
                    headers.merge(shared) { $1 }
                    if headers["content-type"]?.hasPrefix("text/html") == true { headers["content-security-policy"] = (headers["content-security-policy"].map { $0 + ", " } ?? "") + "sandbox allow-scripts" }
                }
                return (HTTPURLResponse(url: url, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: headers)!, data)
            }.value
            guard running.removeValue(forKey: id) != nil else { return }
            Self.all.append((begun, url.absoluteString, made?.1.count ?? 0, Date().timeIntervalSince(begun) * 1000))
            log.append(Entry(url: url.absoluteString, method: method, status: made?.0.statusCode ?? 0, bytes: made?.1.count ?? 0, uploaded: upload?.data.count ?? 0))
            guard let made else { return task.didFailWithError(URLError(.resourceUnavailable)) }
            task.didReceive(made.0)
            task.didReceive(made.1)
            task.didFinish()
        }
    }
    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        stopped += 1
        running.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 64 << 10)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
        return data
    }
}

/// WebKit has no proxy or request filter for a view as CEF has. A content rule list is its nearest: everything but the app's schemes and what a page made itself is blocked.
@MainActor
enum Wall {
    private static var made: WKContentRuleList?
    static func rules() async throws -> WKContentRuleList {
        if let made { return made }
        var rules: [[String: Any]] = [["trigger": ["url-filter": ".*"], "action": ["type": "block"]]]
        for own in ["^imageflow-render://render/", "^imageflow-editor://editor/", "^data:", "^blob:", "^about:"] {
            rules.append(["trigger": ["url-filter": own], "action": ["type": "ignore-previous-rules"]])
        }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: rules), as: UTF8.self)
        made = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "wall", encodedContentRuleList: json)
        return made!
    }
}

@MainActor
enum Views {
    /// Told of each web view that is made: for the bench, which has to draw while the Mac's screen is locked.
    static var made: (WKWebView) -> Void = { _ in }
    /// How long each picture took: the snapshot, and its PNG.
    static var pictures: [(snapshot: Double, png: Double)] = []
    /// Neither a policy nor a rule list governs WebRTC, and WebKit has no setting for it as CEF has. So the pages do not get it.
    static var withoutPeers = true
    /// `viewport`: EditorPage's document names none, and a web view on an iPad then lays it out 980 points wide.
    static func configuration(_ handler: SchemeHandler, wall: WKContentRuleList?, viewport: Bool = true) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        for scheme in ["imageflow-render", "imageflow-editor"] { configuration.setURLSchemeHandler(handler, forURLScheme: scheme) }
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        configuration.suppressesIncrementalRendering = false
        if let wall { configuration.userContentController.add(wall) }
        if Self.withoutPeers {
            configuration.userContentController.addUserScript(WKUserScript(source: "for (const n of Object.getOwnPropertyNames(window)) if (/^(webkit)?RTC/.test(n)) delete window[n];", injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        if viewport {
            configuration.userContentController.addUserScript(WKUserScript(source: """
                if (!document.querySelector('meta[name=viewport]')) { const m = document.createElement('meta'); m.name = 'viewport';
                  m.content = 'width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no'; document.head.append(m); }
                """, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        return configuration
    }
}

// MARK: - The live page

/// The sheet editor in a web view, with the transport of its `PageChannel`.
@MainActor
final class EditorView: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, PageTransport {
    let web: WKWebView, handler: SchemeHandler
    private weak var channel: PageChannel?
    private let rule: NavigationRule
    /// Stands for the document in the main frame: WebKit names frames, not documents, so each navigation that commits counts one on.
    private var document = 1
    private(set) var refusedNavigations: [String] = []
    private(set) var frames: [String: WKFrameInfo] = [:]
    private(set) var fromFrames = 0

    init(channel: PageChannel, wall: WKContentRuleList?, viewport: Bool, answer: @escaping Answer) {
        self.channel = channel
        handler = SchemeHandler(answer)
        rule = NavigationRule(page: EditorPage.url, frames: BookPageServer.origin + "/")
        let configuration = Views.configuration(handler, wall: wall, viewport: viewport)
        // Only the main frame gets the function. `webkit.messageHandlers` itself is there in every frame, which is why `isMainFrame` decides below.
        configuration.userContentController.addUserScript(WKUserScript(source: "window.__imageflowToApp = (text) => webkit.messageHandlers.imageflow.postMessage(text);",
                                                                       injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController.addUserScript(WKUserScript(source: "webkit.messageHandlers.spikeFrame.postMessage(location.href);", injectionTime: .atDocumentStart, forMainFrameOnly: false,
                                                                       in: .defaultClient))
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        Views.made(web)
        let weak = WeakHandler(self)
        configuration.userContentController.add(weak, contentWorld: .page, name: "imageflow")
        configuration.userContentController.add(weak, contentWorld: .defaultClient, name: "spikeFrame")
        web.navigationDelegate = self
        web.uiDelegate = self
        web.isInspectable = true
        web.allowsLinkPreview = false
        #if os(iOS)
        web.scrollView.isScrollEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.pinchGestureRecognizer?.isEnabled = false
        web.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(held)))
        #endif
        channel.attach(self)
    }
    #if os(iOS)
    /// WebKit on iPadOS tells a page of no `contextmenu`. The page is told of one where the finger is held; its answer is the menu to show.
    @objc private func held(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began, !web.isFirstResponder || fieldFrame == nil else { return }
        let at = press.location(in: web)
        web.callAsyncJavaScript("document.elementFromPoint(x, y)?.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: x, clientY: y, button: 2 }))",
                                arguments: ["x": at.x, "y": at.y], in: nil, in: .page) { _ in }
    }
    #endif
    /// The frame a text is typed in, which is there only while it is.
    private var fieldFrame: WKFrameInfo?
    /// Its own `focus()` comes after the tap has ended, and iPadOS then shows neither caret nor keyboard. A call of the app counts as the user's.
    func focusText() {
        guard let frame = fieldFrame else { return }
        web.callAsyncJavaScript("const field = document.querySelector('[contenteditable=true]'); if (document.activeElement !== field) { field?.focus({ preventScroll: true }); getSelection().selectAllChildren(field); }",
                                arguments: [:], in: frame, in: .page) { _ in }
    }
    /// The keyboard stays when the frame that had the focus is gone.
    func endText() {
        fieldFrame = nil
        #if os(iOS)
        web.endEditing(true)
        #endif
    }
    func load() { web.load(URLRequest(url: URL(string: EditorPage.url)!)) }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "spikeFrame" {
            if !message.frameInfo.isMainFrame, let url = message.body as? String {
                frames[url] = message.frameInfo
                if url.contains("view=inline-text") { fieldFrame = message.frameInfo }
            }
            return
        }
        guard let text = message.body as? String else { return }
        let origin = message.frameInfo.securityOrigin
        let isPage = message.frameInfo.isMainFrame && origin.protocol == "imageflow-editor" && origin.host == "editor"
        if !isPage { fromFrames += 1 }
        channel?.received(Data(text.utf8), length: text.utf16.count, from: isPage ? document : 0)
    }

    func introduce(nonce: String, then: @escaping @MainActor (String?) -> Void) {
        web.callAsyncJavaScript("return window.__imageflowChannel?.connect(nonce) ?? null", arguments: ["nonce": nonce], in: nil, in: .page) { result in
            let page = try? result.get() as? String
            DispatchQueue.main.async { then(page) }
        }
    }
    func post(_ text: String, to sender: Int, then: @escaping @MainActor (String?) -> Void) {
        guard sender == document else { return then("The page is another one.") }
        web.callAsyncJavaScript("window.__imageflowChannel.receive(text)", arguments: ["text": text], in: nil, in: .page) { result in
            if case .failure(let error) = result { then(error.localizedDescription) } else { then(nil) }
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { document += 1 }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { channel?.pageEnded() }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let url = action.request.url?.absoluteString ?? "", isMain = action.targetFrame?.isMainFrame ?? true
        if action.targetFrame != nil, !action.shouldPerformDownload, rule.allows(url, isMainFrame: isMain) { return .allow }
        refusedNavigations.append(url)
        return .cancel
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        refusedNavigations.append("popup " + (action.request.url?.absoluteString ?? ""))
        return nil
    }
}
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var to: (any WKScriptMessageHandler)?
    init(_ to: any WKScriptMessageHandler) { self.to = to }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { to?.userContentController(controller, didReceive: message) }
}

// MARK: - Hidden pages

/// `HiddenPageHost` on web views that lie behind everything the window shows: out of a window WebKit draws nothing and holds back timers.
@MainActor
final class WebKitHiddenPages: HiddenPageHost {
    var printFolder: String?
    var sites: ReachableSites?
    private var pages: [String: WebKitHiddenView] = [:]
    static weak var stage: PlatformView?

    func open(_ request: OpenHiddenPageRequest, load: @escaping HiddenPageLoad) async -> HiddenPageReply {
        guard let view = openView(request.page, url: request.url, network: request.network ?? [], viewport: CGSize(width: 1000, height: 1000), scale: 2, load: load, answer: nil) else { return .failed("No page.") }
        do { try await view.loaded(timeout: .milliseconds(request.timeoutMs)) } catch { return .failed(error.localizedDescription) }
        return await evaluate(EvaluateHiddenPageRequest(page: request.page, script: request.script, timeoutMs: request.timeoutMs, maxLength: request.maxLength))
    }
    func evaluate(_ request: EvaluateHiddenPageRequest) async -> HiddenPageReply {
        guard let view = pages[request.page] else { return .closed }
        let reply = await view.evaluate(request.script, timeout: .milliseconds(request.timeoutMs))
        return (reply.value?.utf16.count ?? 0) > request.maxLength ? .tooLarge : reply
    }
    func print(_ request: PrintHiddenPageRequest) async -> HiddenPageReply {
        #if os(macOS)
        guard let print = Self.print, let view = pages[request.page] else { return .failed("Not part of this program.") }
        do { try await print(view.web, request); return HiddenPageReply(value: "") } catch { return .failed(error.localizedDescription) }
        #else
        return .failed("Not part of the spike.")
        #endif
    }
    static var print: (@MainActor (WKWebView, PrintHiddenPageRequest) async throws -> Void)?
    func close(_ page: String) { pages.removeValue(forKey: page)?.close() }
    func closeAll() { for page in Array(pages.keys) { close(page) } }
    func record() async -> [String: Any] { [:] }
    func openView(_ page: String, url: String, network: [String], viewport: CGSize, scale: Double, load: @escaping HiddenPageLoad, answer: HiddenPageAnswer?) -> (any HiddenView)? {
        guard let rule = HiddenPageRule(url: url, network: network, sites: sites, storesPictures: true, appSchemes: ["imageflow-render", "imageflow-editor"]) else { return nil }
        let view = WebKitHiddenView(url, rule, viewport) { url, upload in
            guard rule.access(url, method: upload == nil ? "GET" : "PUT") == .own else { return nil }
            return if let answer { try await answer(url, upload) } else { try await load(url, upload) }
        }
        pages[page] = view
        return view
    }
}

@MainActor
final class WebKitHiddenView: NSObject, HiddenView, WKNavigationDelegate {
    let web: WKWebView, handler: SchemeHandler
    private let rule: HiddenPageRule
    private var job = HiddenPageJob<String?>()
    private(set) var isGone = false
    var viewport: CGSize { web.bounds.size }

    init(_ url: String, _ rule: HiddenPageRule, _ size: CGSize, _ answer: @escaping Answer) {
        self.rule = rule
        handler = SchemeHandler(answer)
        web = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: Views.configuration(handler, wall: nil))
        super.init()
        Views.made(web)
        web.navigationDelegate = self
        web.isInspectable = true
        #if os(iOS)
        web.scrollView.contentInsetAdjustmentBehavior = .never
        WebKitHiddenPages.stage?.insertSubview(web, at: 0)
        #else
        WebKitHiddenPages.stage?.addSubview(web, positioned: .below, relativeTo: nil)
        #endif
        web.load(URLRequest(url: URL(string: url)!))
    }
    func loaded(timeout: Duration) async throws {
        if let problem = await job.value(within: timeout, expired: "The page did not load in time.", cancelled: "Cancelled.") { throw HiddenPageFailure(.failed(problem)) }
    }
    func navigate(to url: String) -> Bool {
        guard !isGone, rule.expect(url) else { return false }
        job = HiddenPageJob()
        web.load(URLRequest(url: URL(string: url)!))
        return true
    }
    func resize(_ size: CGSize) { web.frame.size = size }
    func evaluate(_ script: String, timeout: Duration) async -> HiddenPageReply {
        let job = HiddenPageJob<HiddenPageReply>()
        web.callAsyncJavaScript("return await (\(script)\n)", arguments: [:], in: nil, in: .page) { result in
            switch result {
            case .success(let value): job.settle((value as? String).map { HiddenPageReply(value: $0) } ?? .failed("The page gave no text."))
            case .failure(let error): job.settle(.failed((error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription))
            }
        }
        return await job.value(within: timeout, expired: .timedOut, cancelled: .closed)
    }
    func capture(_ rect: CGRect, scale: Double, jpegQuality: Int, timeout: Duration) async throws -> Data {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = rect
        configuration.snapshotWidth = NSNumber(value: rect.width * scale)
        let begun = Date()
        let image = try await web.takeSnapshot(configuration: configuration), taken = Date()
        defer { Views.pictures.append((taken.timeIntervalSince(begun) * 1000, Date().timeIntervalSince(taken) * 1000)) }
        #if os(iOS)
        let data = image.pngData()
        #else
        let data = image.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        #endif
        guard let png = data else { throw HiddenPageFailure(.failed("No picture.")) }
        return png
    }
    func close() {
        guard !isGone else { return }
        isGone = true
        job.settle("The page is closed.")
        web.stopLoading()
        web.removeFromSuperview()
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { job.settle(nil) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { job.settle(error.localizedDescription) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { isGone = true; job.settle("The renderer ended.") }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        rule.mayNavigate(action.request.url?.absoluteString ?? "", isMainFrame: action.targetFrame?.isMainFrame ?? false) ? .allow : .cancel
    }
}
