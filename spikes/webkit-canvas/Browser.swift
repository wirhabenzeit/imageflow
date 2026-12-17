import AppKit
import WebKit

// WebKit embedding for the canvas spike. The public entry points mirror the
// CEF spike's Bridge.h call sites so spikes/cef/main.swift can be compiled
// against this file with -D WEBKIT.

@MainActor
func IFPrepareApplication() {
    // WKWebView does not need an NSApplication sendEvent: hook.
}

@MainActor
func IFStartCEF() -> Bool {
    IFWebKitRuntime.shared.start()
}

@MainActor
func IFCreateBrowser(_ frame: NSRect, _ url: String) -> NSView? {
    guard let initialURL = IFWebKitNavigationPolicy.initialURL(url) else {
        return nil
    }
    return IFWebKitRuntime.shared.createBrowser(frame: frame, initialURL: initialURL)
}

@MainActor
func IFStopCEF() {
    IFWebKitRuntime.shared.stop()
}

/// Test-only helper used by the parent spike measurements.
@MainActor
func webKitSnapshot(_ view: NSView) async throws -> NSImage {
    guard let webView = IFWebKitViewLookup.webView(in: view) else {
        throw IFWebKitError.browserNotFound
    }
    let configuration = WKSnapshotConfiguration()
    if !webView.bounds.isEmpty {
        configuration.rect = webView.bounds
    }
    configuration.afterScreenUpdates = true
    return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<NSImage, Error>) in
        webView.takeSnapshot(with: configuration) { image, error in
            if let error = error {
                continuation.resume(throwing: error)
            } else if let image = image {
                continuation.resume(returning: image)
            } else {
                continuation.resume(throwing: IFWebKitError.snapshotUnavailable)
            }
        }
    }
}

/// Snapshots the live editor's currently mounted sheet, without creating a second web view or
/// content process, and returns PNG data exactly `pixelWidth` pixels wide.
///
/// The live editor keeps the selected spread in `iframe.canvas-live-frame` at the viewport size
/// (see spikes/native-canvas/live-editor.mjs). Editor overlays are hidden with a temporary style
/// element while the snapshot is taken and removed afterwards. When `expectedRevision` is given
/// (the revision in the finish reply's preview URL), this waits for the live iframe to display
/// that revision, so a snapshot taken right after a save does not capture the previous revision.
@MainActor
func webKitSnapshotSheet(_ view: NSView, pixelWidth: Int,
                         expectedRevision: String? = nil,
                         expectedSpread: String? = nil) async throws -> Data {
    guard let webView = IFWebKitViewLookup.webView(in: view) else {
        throw IFWebKitError.browserNotFound
    }
    guard pixelWidth > 0 else { throw IFWebKitError.snapshotUnavailable }

    let hideID = "imageflow-native-sheet-snapshot-hide"
    let prepareScript = """
        const deadline = Date.now() + 10000;
        const raf = () => new Promise((resolve) => {
          let settled = false;
          const finish = () => { if (settled) return; settled = true; clearTimeout(timer); resolve(); };
          const timer = setTimeout(finish, 120);
          requestAnimationFrame(finish);
        });
        let frame = null;
        for (;;) {
          frame = [...document.querySelectorAll('iframe.canvas-live-frame')].find((node) => {
            const sheet = node.closest('.canvas-sheet');
            if (!sheet) return false;
            const style = getComputedStyle(sheet);
            if (style.display === 'none' || style.visibility === 'hidden') return false;
            if (!node.hasAttribute('data-current') || !node.hasAttribute('data-ready')) return false;
            if (expectedRevision && node.dataset.revision !== expectedRevision) return false;
            if (expectedSpread && node.dataset.spread !== expectedSpread) return false;
            const rect = node.getBoundingClientRect();
            return rect.width > 0 && rect.height > 0;
          });
          if (frame) break;
          if (Date.now() >= deadline) {
            const visible = [...document.querySelectorAll('iframe.canvas-live-frame')].map((node) => ({
              spread: node.dataset.spread || '', revision: node.dataset.revision || '',
              ready: node.hasAttribute('data-ready'), current: node.hasAttribute('data-current'),
              width: node.getBoundingClientRect().width, height: node.getBoundingClientRect().height,
            }));
            return JSON.stringify({ ok: false, reason: 'live sheet iframe not ready', visible });
          }
          await raf();
        }
        let style = document.getElementById(hideID);
        if (!style) {
          style = document.createElement('style');
          style.id = hideID;
          (document.head || document.documentElement).appendChild(style);
        }
        style.textContent = `
          .inline-text-editor, .inline-editor-bar, .crop-editor, .crop-toolbar, .edit-popover,
          .item-controls.editing-bar, .element-editor, .guides, .cover-guides,
          .sheet-selection, .facing-page-selection, .active-spread-page,
          .canvas-sheet-hover, .sheet-hover { visibility: hidden !important; }
          html, body, iframe.canvas-live-frame { caret-color: transparent !important; }
        `;
        await raf();
        await raf();
        const rect = frame.getBoundingClientRect();
        return JSON.stringify({
          ok: true, x: rect.left, y: rect.top, width: rect.width, height: rect.height,
          revision: frame.dataset.revision || '', spread: frame.dataset.spread || '',
          visibility: document.visibilityState,
        });
        """
    let prepared: [String: Any]
    do {
        let raw = try await webView.callAsyncJavaScript(
            prepareScript,
            arguments: [
                "hideID": hideID,
                "expectedRevision": expectedRevision ?? "",
                "expectedSpread": expectedSpread ?? "",
            ],
            in: nil, contentWorld: .page)
        guard let text = raw as? String,
              let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["ok"] as? Bool == true,
              let x = (object["x"] as? NSNumber)?.doubleValue,
              let y = (object["y"] as? NSNumber)?.doubleValue,
              let width = (object["width"] as? NSNumber)?.doubleValue,
              let height = (object["height"] as? NSNumber)?.doubleValue else {
            let detail = (raw as? String) ?? "no result"
            throw IFWebKitError.snapshotUnavailableDetail("Live sheet is not ready: \(detail)")
        }
        prepared = ["x": x, "y": y, "width": width, "height": height]
    } catch let error as IFWebKitError {
        throw error
    } catch {
        throw IFWebKitError.snapshotUnavailableDetail(error.localizedDescription)
    }

    let restoreScript = "document.getElementById(hideID)?.remove(); return true;"
    func restore() async {
        _ = try? await webView.callAsyncJavaScript(restoreScript, arguments: ["hideID": hideID], in: nil, contentWorld: .page)
    }
    do {
        let x = prepared["x"] as! Double
        let y = prepared["y"] as! Double
        let width = prepared["width"] as! Double
        let height = prepared["height"] as! Double
        var sheetRect = CGRect(x: x, y: y, width: width, height: height)
        sheetRect = sheetRect.intersection(webView.bounds)
        guard !sheetRect.isNull, !sheetRect.isEmpty,
              sheetRect.width >= 1, sheetRect.height >= 1 else {
            throw IFWebKitError.snapshotUnavailableDetail("Invalid live sheet bounds: \(x), \(y), \(width) × \(height).")
        }

        let backingScale = max(1, webView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        let configuration = WKSnapshotConfiguration()
        configuration.rect = sheetRect
        configuration.snapshotWidth = NSNumber(value: Double(pixelWidth) / Double(backingScale))
        configuration.afterScreenUpdates = true
        let image: NSImage = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<NSImage, Error>) in
            webView.takeSnapshot(with: configuration) { image, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if let image = image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: IFWebKitError.snapshotUnavailable)
                }
            }
        }
        await restore()
        let targetHeight = max(1, Int((Double(pixelWidth) * Double(sheetRect.height) / Double(sheetRect.width)).rounded()))
        return try liveSheetPNG(from: image, pixelWidth: pixelWidth, targetHeight: targetHeight, backingScale: backingScale)
    } catch {
        await restore()
        throw error
    }
}

private func liveSheetPNG(from image: NSImage, pixelWidth: Int, targetHeight: Int, backingScale: CGFloat) throws -> Data {
    var proposed = NSRect(origin: .zero, size: image.size)
    guard let snapshot = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else {
        throw IFWebKitError.snapshotUnavailable
    }
    let finalImage: CGImage
    if snapshot.width == pixelWidth && snapshot.height == targetHeight {
        finalImage = snapshot
    } else {
        guard let context = CGContext(data: nil, width: pixelWidth, height: targetHeight,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: snapshot.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw IFWebKitError.snapshotUnavailable
        }
        context.interpolationQuality = .high
        context.draw(snapshot, in: CGRect(x: 0, y: 0, width: pixelWidth, height: targetHeight))
        guard let resized = context.makeImage() else {
            throw IFWebKitError.snapshotUnavailable
        }
        finalImage = resized
    }
    let representation = NSBitmapImageRep(cgImage: finalImage)
    representation.size = NSSize(width: CGFloat(pixelWidth) / backingScale, height: CGFloat(targetHeight) / backingScale)
    guard let png = representation.representation(using: .png, properties: [:]) else {
        throw IFWebKitError.snapshotUnavailable
    }
    return png
}

/// Test-only helper used by the parent spike measurements.
@MainActor
func webKitEval(_ view: NSView, _ script: String) async throws -> Any? {
    guard let webView = IFWebKitViewLookup.webView(in: view) else {
        throw IFWebKitError.browserNotFound
    }
    return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any?, Error>) in
        webView.evaluateJavaScript(script) { result, error in
            if let error = error {
                continuation.resume(throwing: error)
            } else {
                continuation.resume(returning: result)
            }
        }
    }
}

// MARK: - Navigation policy

enum IFWebKitNavigationPolicy {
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
final class IFWebKitRuntime {
    static let shared = IFWebKitRuntime()

    private static let ruleListIdentifier = "imageflow-webkit-canvas-rules-v1"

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
    private let browsers = NSHashTable<IFWebKitBrowserView>.weakObjects()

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
        let container = IFWebKitBrowserView(frame: frame)
        browsers.add(container)
        ensureRuleList { [weak container] list in
            guard let container, !container.isStopped, let list else { return }
            container.install(ruleList: list)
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
            }
            for waiter in waiters { waiter(nil) }
        }
    }
}

// MARK: - Delegate

@MainActor
final class IFWebKitNavigationDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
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
        if IFWebKitNavigationPolicy.allows(navigationAction.request.url, isMainFrame: isMainFrame) {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let isMainFrame = navigationResponse.isForMainFrame
        guard IFWebKitNavigationPolicy.allows(navigationResponse.response.url, isMainFrame: isMainFrame),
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
final class IFWebKitBrowserView: NSView {
    let webView: WKWebView
    private let navigationDelegate: IFWebKitNavigationDelegate
    private(set) var isStopped = false

    override init(frame frameRect: NSRect) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore.nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // The editor prepares spreads while the view is nearly transparent or
        // the window is in the background. Keep WebKit from throttling it.
        if ProcessInfo.processInfo.environment["WEBKIT_THROTTLE"] != "1" {
            configuration.preferences.inactiveSchedulingPolicy = .none
        }
        let pagePreferences = WKWebpagePreferences()
        pagePreferences.allowsContentJavaScript = true
        configuration.defaultWebpagePreferences = pagePreferences

        if ProcessInfo.processInfo.environment["CANVAS_TRACE"] == "1" {
            // Test only: once a second, report each frame's render progress on stderr.
            configuration.userContentController.add(IFTraceHandler.shared, name: "trace")
            configuration.userContentController.addUserScript(WKUserScript(source: """
                (() => {
                  let ticks = 0; const tick = () => { ticks++; requestAnimationFrame(tick); }; requestAnimationFrame(tick);
                  const name = location.pathname.split('/').slice(-1)[0].slice(0, 12) || 'top';
                  const post = (m) => { try { webkit.messageHandlers.trace.postMessage(name + ' ' + m); } catch {} };
                  for (const k of ['error', 'warn']) { const o = console[k]; console[k] = (...a) => { post('console.' + k + ' ' + a.map(String).join(' ').slice(0, 300)); o.apply(console, a); }; }
                  addEventListener('error', (e) => post('error ' + e.message));
                  setInterval(() => {
                    const s = window.imageflowRenderStatus;
                    post(JSON.stringify({ t: Math.round(performance.now()), raf: ticks, vis: document.visibilityState, fonts: document.fonts?.status,
                      render: s && (s.state + (s.message ? ':' + String(s.message).slice(0, 80) : '')), imgs: [...document.images].filter(i => !i.complete).length, stage: window.__ifStage, refresh: window.__ifRefreshTimeout, gaveUp: window.__ifRefreshGaveUp }));
                    ticks = 0;
                  }, 1000);
                })();
                """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        let web = WKWebView(frame: .zero, configuration: configuration)
        let delegate = IFWebKitNavigationDelegate()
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
        if ProcessInfo.processInfo.environment["CANVAS_ASSUME_VISIBLE"] == "1" {
            // Test only: render as if the window were visible while the display sleeps or is locked.
            let selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
            if web.responds(to: selector), let method = web.method(for: selector) {
                typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
                unsafeBitCast(method, to: Setter.self)(web, selector, false)
            }
        }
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
enum IFWebKitViewLookup {
    static func webView(in view: NSView) -> WKWebView? {
        if let browser = view as? IFWebKitBrowserView {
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

enum IFWebKitError: LocalizedError {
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


/// Test only: prints trace messages posted by CANVAS_TRACE pages.
final class IFTraceHandler: NSObject, WKScriptMessageHandler {
    static let shared = IFTraceHandler()
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        fputs("trace \(message.body)\n", stderr)
    }
}
