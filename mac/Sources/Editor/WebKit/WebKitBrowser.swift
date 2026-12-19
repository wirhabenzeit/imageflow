import AppKit
import WebKit

// The WKWebView that hosts the editor: a nonpersistent data store, no popups or downloads, and a content rule list
// that blocks every load but loopback http, blob: and about:.

// MARK: - Navigation policy

enum WebKitNavigationPolicy {
    /// Only loopback http is allowed for page/frame origins.
    static func isLoopbackHTTP(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "http",
              components.user == nil,
              components.password == nil,
              let host = components.host?.lowercased() else {
            return false
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }

    static func isAbout(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "about" else { return false }
        let lower = url.absoluteString.lowercased()
        return lower == "about:blank" || lower.hasPrefix("about:blank?") ||
            lower.hasPrefix("about:blank#") || lower == "about:srcdoc" ||
            lower.hasPrefix("about:srcdoc?") || lower.hasPrefix("about:srcdoc#")
    }

    static func isBlob(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "blob"
    }

    static func initialURL(_ raw: String) -> URL? {
        let string = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if string.isEmpty || string.lowercased() == "about:blank" {
            return URL(string: "about:blank")
        }
        guard let url = URL(string: string), isLoopbackHTTP(url) else {
            return nil
        }
        return url
    }

    static func allows(_ url: URL?, isMainFrame: Bool) -> Bool {
        guard let url else { return false }
        if isLoopbackHTTP(url) {
            return true
        }
        if isAbout(url) {
            if isMainFrame {
                let lower = url.absoluteString.lowercased()
                return lower == "about:blank" || lower.hasPrefix("about:blank?") ||
                    lower.hasPrefix("about:blank#")
            }
            return true
        }
        if isBlob(url) {
            return !isMainFrame
        }
        return false
    }
}

// MARK: - Runtime / rule list

@MainActor
final class WebKitRuntime {
    static let shared = WebKitRuntime()

    private static let ruleListIdentifier = "imageflow-editor-rules-v1"

    // WebKit's content blocker regex syntax has no disjunctions, so each
    // loopback host gets its own exception rule. Rules are evaluated in order:
    // block every hierarchical URL scheme, then ignore that block for loopback
    // http, blob: and about: loads.
    private static let ruleListJSON = #"""
    [
      {"trigger":{"url-filter":"^[a-zA-Z][a-zA-Z0-9+.-]*://"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^http://127\\.0\\.0\\.1(:[0-9]+)?([/?#].*)?$"},"action":{"type":"ignore-previous-rules"}},
      {"trigger":{"url-filter":"^http://localhost(:[0-9]+)?([/?#].*)?$"},"action":{"type":"ignore-previous-rules"}},
      {"trigger":{"url-filter":"^http://\\[::1\\](:[0-9]+)?([/?#].*)?$"},"action":{"type":"ignore-previous-rules"}},
      {"trigger":{"url-filter":"^blob:"},"action":{"type":"ignore-previous-rules"}},
      {"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}}
    ]
    """#

    private var started = false
    private var stopped = false
    private var ruleList: WKContentRuleList?
    private var ruleListCompiling = false
    private var ruleListFailed = false
    private var ruleListWaiters: [(WKContentRuleList?) -> Void] = []
    private let browsers = NSHashTable<WebKitBrowserView>.weakObjects()

    func start() -> Bool {
        if started {
            return true
        }
        if stopped {
            return false
        }
        started = true
        compileRuleListIfNeeded()
        return true
    }

    func createBrowser(frame: NSRect, initialURL: URL) -> NSView? {
        guard started, !stopped else { return nil }
        let container = WebKitBrowserView(frame: frame)
        browsers.add(container)
        ensureRuleList { [weak container] list in
            guard let container, !container.isStopped else { return }
            if let list {
                container.install(ruleList: list)
            } else {
                // Content rules are defense in depth; the navigation delegate still enforces the
                // loopback-only origin policy. Load anyway so the editor does not stay blank forever.
                fputs("WebKit editor is loading without content rules (compilation failed; navigation policy still active)\n", stderr)
            }
            container.load(initialURL)
        }
        return container
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        ruleListWaiters.removeAll()
        for browser in browsers.allObjects {
            browser.stop()
        }
        browsers.removeAllObjects()
        ruleList = nil
        ruleListCompiling = false
    }

    /// The compiled origin/scheme rule list, shared with the offscreen sheet snapshotter so rendered
    /// sheets get the same subresource blocking as the editor. Calls back nil if compilation failed
    /// (already logged) or the runtime is stopped.
    func sharedRuleList(_ completion: @escaping (WKContentRuleList?) -> Void) {
        ensureRuleList(completion)
    }

    private func ensureRuleList(_ completion: @escaping (WKContentRuleList?) -> Void) {
        if let ruleList {
            completion(ruleList)
            return
        }
        if ruleListFailed || stopped {
            completion(nil)
            return
        }
        ruleListWaiters.append(completion)
        compileRuleListIfNeeded()
    }

    private func compileRuleListIfNeeded() {
        if ruleList != nil || ruleListCompiling || ruleListFailed || stopped {
            return
        }
        ruleListCompiling = true
        guard let store = WKContentRuleListStore.default() else {
            finishRuleListCompilation(ruleList: nil, error: nil)
            return
        }
        store.compileContentRuleList(forIdentifier: Self.ruleListIdentifier,
                                      encodedContentRuleList: Self.ruleListJSON) { [weak self] list, error in
            guard let self else { return }
            self.finishRuleListCompilation(ruleList: list, error: error)
        }
    }

    private func finishRuleListCompilation(ruleList list: WKContentRuleList?, error: Error?) {
        guard !stopped else { return }
        ruleListCompiling = false
        let waiters = ruleListWaiters
        ruleListWaiters.removeAll()
        if let list = list, error == nil {
            ruleList = list
            for waiter in waiters { waiter(list) }
        } else {
            ruleListFailed = true
            if let error = error {
                fputs("WebKit content rule list compilation failed: \(error.localizedDescription)\n", stderr)
            } else {
                fputs("WebKit content rule list compilation returned no list.\n", stderr)
            }
            for waiter in waiters { waiter(nil) }
        }
    }
}

// MARK: - Delegate

@MainActor
final class WebKitNavigationDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.cancel)
            return
        }
        guard navigationAction.targetFrame != nil else {
            // Never open a new window or popup.
            decisionHandler(.cancel)
            return
        }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? false
        if WebKitNavigationPolicy.allows(navigationAction.request.url, isMainFrame: isMainFrame) {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let isMainFrame = navigationResponse.isForMainFrame
        guard WebKitNavigationPolicy.allows(navigationResponse.response.url, isMainFrame: isMainFrame),
              navigationResponse.canShowMIMEType else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        return nil
    }
}

// MARK: - View

@MainActor
final class WebKitBrowserView: NSView {
    let webView: WKWebView
    private let navigationDelegate: WebKitNavigationDelegate
    private(set) var isStopped = false

    override init(frame frameRect: NSRect) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore.nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // The editor prepares spreads while the view is nearly transparent or
        // the window is in the background. Keep WebKit from throttling it.
        configuration.preferences.inactiveSchedulingPolicy = .none
        let pagePreferences = WKWebpagePreferences()
        pagePreferences.allowsContentJavaScript = true
        configuration.defaultWebpagePreferences = pagePreferences
        let web = WKWebView(frame: .zero, configuration: configuration)
        let delegate = WebKitNavigationDelegate()
        self.webView = web
        self.navigationDelegate = delegate
        super.init(frame: frameRect)

        wantsLayer = true
        autoresizesSubviews = true

        web.frame = bounds
        web.autoresizingMask = [.width, .height]
        web.navigationDelegate = delegate
        web.uiDelegate = delegate
        web.allowsMagnification = false
        web.allowsBackForwardNavigationGestures = false
        addSubview(web)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Keep the view drawable at alphaValue 0.01 while inactive, matching
        // the CEF container: only accept input once it is fully shown.
        if alphaValue < 0.5 || isHidden {
            return nil
        }
        return super.hitTest(point)
    }

    override func layout() {
        super.layout()
        if webView.frame != bounds {
            webView.frame = bounds
        }
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        if webView.frame != bounds {
            webView.frame = bounds
        }
    }

    func install(ruleList: WKContentRuleList) {
        guard !isStopped else { return }
        webView.configuration.userContentController.add(ruleList)
    }

    func load(_ url: URL) {
        guard !isStopped else { return }
        webView.load(URLRequest(url: url))
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeAllContentRuleLists()
        webView.removeFromSuperview()
    }
}

// MARK: - View lookup / errors

@MainActor
enum WebKitViewLookup {
    static func webView(in view: NSView) -> WKWebView? {
        if let browser = view as? WebKitBrowserView {
            return browser.webView
        }
        if let webView = view as? WKWebView {
            return webView
        }
        for subview in view.subviews {
            if let found = webView(in: subview) {
                return found
            }
        }
        return nil
    }
}

enum WebKitError: LocalizedError {
    case browserNotFound
    case snapshotUnavailable
    case snapshotUnavailableDetail(String)

    var errorDescription: String? {
        switch self {
        case .browserNotFound:
            return "No WebKit browser is hosted by the given view."
        case .snapshotUnavailable:
            return "WebKit did not return a snapshot image."
        case .snapshotUnavailableDetail(let detail):
            return detail
        }
    }
}


