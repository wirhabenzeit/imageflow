import Foundation
import ImageFlowAppSupport
import ImageFlowBookCore
import ImageFlowOpenBook
import ImageFlowPageChannel
import WebKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The page of the editor, or of a presentation, in a web view: what it loads and where it may go, and the transport of its `PageChannel`. The view around it, with its zoom, keys and
/// touches, is each platform's own.
@MainActor
public final class WebEditorPage: NSObject {
    public let web: WKWebView
    private weak var channel: PageChannel?
    /// Pixels for a point of the screen.
    static var screenScale: Double {
        #if os(macOS)
        Double(NSScreen.main?.backingScaleFactor ?? 2)
        #else
        Double(UITraitCollection.current.displayScale)
        #endif
    }
    private let rule: NavigationRule, page: URL?
    private var gate: WebGate!, starting: Task<Void, Never>?
    private var isClosed = false
    /// Stands for the document in the main frame: WebKit names frames, not documents, so each one that comes counts one on.
    private var document = 1

    /// `answer`: what the page and its frames get, from `imageflow-editor:` and `imageflow-render:`. `make`: the platform's kind of web view.
    public init(url: String, frames: String?, sites: ReachableSites?, channel: PageChannel, isInspectable: Bool = false, answer: @escaping @Sendable (_ url: String, _ upload: HiddenPageUpload?) async -> HiddenPageResponse?,
                make: (WKWebViewConfiguration) -> WKWebView) {
        (self.channel, page, rule) = (channel, URL(string: url), NavigationRule(page: url, frames: frames))
        let configuration = WebPages.configuration(WebSchemes(answer)), content = configuration.userContentController
        // `webkit.messageHandlers` is there in every frame, also in those of a template: `isMainFrame` below tells who speaks, and the channel's secret.
        content.addUserScript(WKUserScript(source: "window.__imageflowToApp = (text) => webkit.messageHandlers.imageflow.postMessage(text);", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // WebKit counts the zoom of the page in, and the canvas zooms the page (`WebSheetView`). A sheet is drawn for the pixels of the screen, as in the embedded Chromium: with another number
        // at each zoom, none of the pictures that its preview has drawn, as its maps, would fit, and each would be drawn anew as the sheet opens.
        content.addUserScript(WKUserScript(source: "Object.defineProperty(window, 'devicePixelRatio', { configurable: true, get: () => \(Self.screenScale) });", injectionTime: .atDocumentStart, forMainFrameOnly: false))
        // In a world of its own, which no page sees.
        content.addUserScript(WKUserScript(source: "addEventListener('beforeinput', () => webkit.messageHandlers.input.postMessage(null), true);", injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        // The field of a text is in a frame of the template's own, which loads after the click that opens it. A frame of another origin that asks for the keys itself then gets none:
        // it asks here (`focusField`). An iPad brings no keyboard up either.
        content.addUserScript(WKUserScript(source: """
            if (parent !== window && new URLSearchParams(location.search).get('view') === 'inline-text') {
              const look = () => { if (document.querySelector('[contenteditable=true]')) { seen.disconnect(); webkit.messageHandlers.field.postMessage(null); } };
              const seen = new MutationObserver(look);
              seen.observe(document, { subtree: true, childList: true, attributes: true, attributeFilter: ['contenteditable'] });
            }
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        // A sheet is drawn by a frame that takes no clicks (`pointer-events: none`). WebKit gives it those for a menu all the same, and would show its own: they are the page's, at the same place.
        content.addUserScript(WKUserScript(source: """
            if (parent !== window && new URLSearchParams(location.search).get('view') === 'sheet')
              addEventListener('contextmenu', (event) => { event.preventDefault(); event.stopImmediatePropagation(); if (event.isTrusted) webkit.messageHandlers.menu.postMessage([event.clientX, event.clientY]); }, true);
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        // WebKit gives a frame of another origin only every other animation frame until the user has done something in it, and nobody does in the frame that draws a sheet: the page
        // takes the clicks. The sheet waits for four such frames before it says that it is drawn, so another sheet came after 133 ms where the embedded Chromium takes 67. What the
        // app runs in a frame counts as the user's doing (`lively`), so each frame says when it has a document.
        content.addUserScript(WKUserScript(source: "if (parent !== window) webkit.messageHandlers.frame.postMessage(null);", injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        web = make(configuration)
        super.init()
        let weak = WeakHandler(self)
        content.add(weak, contentWorld: .defaultClient, name: "frame")
        content.add(weak, contentWorld: .page, name: "imageflow")
        content.add(weak, contentWorld: .defaultClient, name: "input")
        content.add(weak, contentWorld: .defaultClient, name: "field")
        content.add(weak, contentWorld: .defaultClient, name: "menu")
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsLinkPreview = false
        web.isInspectable = isInspectable
        gate = WebGate(content) { sites?.all ?? [] }
        sites?.follow { [weak self] in
            guard let self, !self.isClosed else { return false }
            self.gate.follow()
            return true
        }
        channel.attach(self)
        starting = Task { [weak self] in
            // Without a wall there is no page: the channel then says that it did not answer.
            do { try await self?.gate.close() } catch {
                fputs("ImageFlow: the editor has no page: \(error.localizedDescription)\n", stderr)
                return
            }
            guard let self, !self.isClosed, let page = self.page else { return }
            self.web.load(URLRequest(url: page))
        }
    }
    public func close() {
        isClosed = true
        starting?.cancel()
        web.stopLoading()
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        web.removeFromSuperview()
    }

    /// What the app runs in a frame counts as the user's doing. All of the text is selected, as the page does itself, unless the user has been in it already.
    private func focusField(in frame: WKFrameInfo) {
        web.callAsyncJavaScript("""
            const field = document.querySelector('[contenteditable=true]');
            if (!field || document.hasFocus() && document.activeElement === field) return;
            field.focus({ preventScroll: true });
            getSelection().selectAllChildren(field);
            """, arguments: [:], in: frame, in: .defaultClient) { _ in }
    }

    /// A script that does nothing, run in a frame: from then on its document has every animation frame of the page. This is how WebKit is, not something it promises; without it
    /// the frame is only slower (spikes/ipad-webkit).
    private func lively(_ frame: WKFrameInfo) { web.evaluateJavaScript("0", in: frame, in: .defaultClient) { _ in } }

    /// A text as it is, any other value as JSON.
    public func evaluate(_ expression: String) async throws -> String? { try await WebPages.value(of: expression, in: web) }
    /// All that the view shows, `width` pixels wide.
    public func picture(width: Int) async throws -> Data { try await WebPages.picture(of: web, web.bounds, width: width) }
}

extension WebEditorPage: PageTransport {
    public func introduce(nonce: String, then: @escaping @MainActor (String?) -> Void) {
        // In the main frame, so no other sees the nonce.
        web.callAsyncJavaScript("return window.__imageflowChannel?.connect(nonce) ?? null", arguments: ["nonce": nonce], in: nil, in: .page) { result in
            let page = try? result.get() as? String
            // Behind the introduction itself.
            DispatchQueue.main.async { then(page) }
        }
    }
    public func post(_ text: String, to sender: Int, then: @escaping @MainActor (String?) -> Void) {
        guard !isClosed else { return then("The editor is closed.") }
        guard sender == document else { return then("The page is another one.") }
        web.callAsyncJavaScript("window.__imageflowChannel.receive(text)", arguments: ["text": text], in: nil, in: .page) { result in
            let problem: String? = if case .failure(let error) = result { WebPages.words(error) } else { nil }
            DispatchQueue.main.async { then(problem) }
        }
    }
}

extension WebEditorPage: WKScriptMessageHandler {
    public func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        switch message.name {
        case "input": channel?.onInput?(); return
        case "frame": if !isClosed, !message.frameInfo.isMainFrame { lively(message.frameInfo) }; return
        case "field": if !isClosed, !message.frameInfo.isMainFrame { focusField(in: message.frameInfo) }; return
        case "menu":
            guard !isClosed, let at = message.body as? [Double], at.count == 2 else { return }
            // Where the page has that frame, over which something of its own may lie. The sheet that is edited fills the page.
            web.callAsyncJavaScript("""
                const on = document.elementFromPoint(x, y);
                if (on && on.tagName !== 'IFRAME') on.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, view: window, clientX: x, clientY: y, button: 2 }));
                """, arguments: ["x": at[0], "y": at[1]], in: nil, in: .defaultClient) { _ in }
            return
        default: break
        }
        guard let text = message.body as? String else { return }
        // 0 is nobody the channel listens to.
        channel?.received(Data(text.utf8), length: text.utf16.count, from: message.frameInfo.isMainFrame ? document : 0)
    }
}
/// The controller keeps its handlers.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    private weak var to: (any WKScriptMessageHandler)?
    init(_ to: any WKScriptMessageHandler) { self.to = to }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { to?.userContentController(controller, didReceive: message) }
}

extension WebEditorPage: WKNavigationDelegate, WKUIDelegate {
    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { document += 1 }
    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { channel?.pageEnded() }
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let url = action.request.url?.absoluteString ?? ""
        if let frame = action.targetFrame, !action.shouldPerformDownload, rule.allows(url, isMainFrame: frame.isMainFrame) { return .allow }
        fputs("ImageFlow: refused a navigation of the editor to \(action.request.url?.host() ?? "")\n", stderr)
        return .cancel
    }
    public func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy { response.canShowMIMEType ? .allow : .cancel }
    public func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }
}
