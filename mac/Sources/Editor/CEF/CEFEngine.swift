import AppKit
import ImageFlowAppSupport
import ImageFlowOpenBook
import ImageFlowPageChannel

/// The editor in an embedded Chromium (CEF), the engine the Electron app's artwork and print export already use.
@MainActor
final class CEFEngine: EditorEngine {
    let name = "CEF"

    /// Before `NSApplication.shared` is first used.
    func prepare() { IFPrepareApplication() }
    func start() throws {
        prepare()
        if let problem = IFStartCEF() { throw EditorError(problem) }
    }

    func makeEditorView(frame: NSRect, url: String, renderURL: String?, sites: ReachableSites?, channel: PageChannel, server: EditorAnswer?) -> NSView? {
        let rule = NavigationRule(page: url, frames: renderURL)
        let requests = sites.map { EditorRequestRule(served: [url, renderURL].compactMap { $0 }, sites: $0) }
        // What the app answers itself goes to no proxy.
        let served = server == nil ? [url, renderURL].compactMap { $0 } : []
        let proxy = { sites?.proxy(served: served, route: HiddenPageProxy.systemRoute).preference }
        let notices = IFPageNotices()
        // The view's browser keeps these blocks, and the channel the transport weakly.
        notices.message = { [weak channel] text, length, context in channel?.received(text, length: length, from: Int(context)) }
        notices.loaded = { [weak channel] in channel?.pageMayHaveChanged() }
        notices.input = { [weak channel] in channel?.onInput?() }
        notices.ended = { [weak channel] in channel?.pageEnded() }
        guard let view = IFCreateBrowser(frame, url, { rule.allows($0, isMainFrame: $1) }, requests.map { rule in { @Sendable url in rule.allows(url) } }, proxy(), notices, server.map(Self.delegate)) else { return nil }
        notices.ended = { [weak view, weak channel] in
            if let view { IFCEFPageEnded(view) }
            channel?.pageEnded()
        }
        sites?.follow { [weak view] in
            guard let view, let proxy = proxy() else { return false }
            IFSetBrowserProxy(view, proxy)
            return true
        }
        channel.attach(CEFPageTransport(view: view))
        return view
    }

    /// Answers the page off the main thread.
    private static func delegate(_ answer: @escaping EditorAnswer) -> IFHiddenPageDelegate {
        let delegate = IFHiddenPageDelegate()
        delegate.sentCookie = { _ in }
        delegate.refused = { kind, url in DispatchQueue.main.async { fputs("ImageFlow: refused a request of the editor (\(kind)) to \(URL(string: url)?.host ?? "")\n", stderr) } }
        delegate.loadAnywhere = { url, body, type, respond in
            let upload = body.map { HiddenPageUpload(data: $0, type: type ?? "") }
            Task.detached(priority: .userInitiated) {
                guard let response = await answer(url, upload) else { return respond(0, nil, nil, nil) }
                switch response.body {
                case .data(let data): respond(Int32(response.status), response.headers, data, nil)
                case .file(let path): respond(Int32(response.status), response.headers, nil, path)
                }
            }
        }
        return delegate
    }

    func closeEditorView(_ view: NSView) {
        IFCloseBrowser(view)
        view.removeFromSuperview()
    }

    func click(_ view: NSView, at point: CGPoint) {
        // Replaying a click from a preview bypasses NSView.mouseDown. Give the
        // surface keyboard focus as well as sending the click to Chromium.
        view.window?.makeFirstResponder(view)
        IFClickBrowser(view, Int32(point.x), Int32(point.y))
    }

    func exposeChannelToFrames(_ view: NSView) { IFCEFInstallPageFunction(view) }

    func evaluate(_ view: NSView, _ expression: String) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            IFCEFEvaluateJavaScript(view, expression) { result, error in
                if let error { continuation.resume(throwing: EditorError(error)) } else { continuation.resume(returning: result) }
            }
        }
    }

    /// The PNG of a CSS-pixel rect scaled by `scale`; an empty rect at the origin with scale 1 captures the viewport
    /// at its backing size.
    func capture(_ view: NSView, _ rect: CGRect, scale: Double) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            IFCEFCapturePNG(view, rect.minX, rect.minY, rect.width, rect.height, scale) { png, error in
                if let error { continuation.resume(throwing: EditorError(error)) }
                else if let png { continuation.resume(returning: png) }
                else { continuation.resume(throwing: EditorError("CEF returned no image.")) }
            }
        }
    }

    func page(in view: NSView) -> (any EditorPageView)? { CEFPageView(view, self) }

    func stop() { IFStopCEF() }
}

/// The page of a view, for the rules that are the same whatever the engine (`ImageFlowLiveEditor`).
@MainActor
private final class CEFPageView: EditorPageView {
    private weak var view: NSView?
    private let engine: CEFEngine
    init(_ view: NSView, _ engine: CEFEngine) { (self.view, self.engine) = (view, engine) }

    func finishComposing() { if let view { IFSurfaceFinishComposing(view) } }

    /// The live iframe fills the editor view. Capture the viewport at its backing size, so Chromium never
    /// zooms the outgoing spread during the handoff.
    func picture(of rect: CGRect) async throws -> Data {
        guard let view else { throw EditorError("The editor is closed.") }
        guard abs(rect.minX) <= 1, abs(rect.minY) <= 1,
              abs(rect.width - view.bounds.width) <= 1, abs(rect.height - view.bounds.height) <= 1 else {
            throw EditorError("The live sheet does not fill the editor view.")
        }
        // Zoomed in far, the browser paints only a part of the sheet.
        await withCheckedContinuation { ready in IFSurfaceHoldWhole(view) { ready.resume() } }
        defer { IFSurfaceReleaseWhole(view) }
        return try await engine.capture(view, .zero, scale: 1)
    }
}

/// Reaches the page through the DevTools protocol, which names JavaScript contexts: a text goes to the one that
/// introduced itself, not to whatever the main frame shows by then.
@MainActor
private final class CEFPageTransport: PageTransport {
    private weak var view: NSView?
    init(view: NSView) { self.view = view }

    func introduce(nonce: String, then: @escaping @MainActor (String?) -> Void) {
        guard let view else { return then(nil) }
        // Evaluated in the main frame, so no other frame sees the nonce.
        IFCEFEvaluateJavaScript(view, "window.__imageflowChannel?.connect('\(nonce)')") { page, _ in
            // Behind the introduction itself, which comes through the main queue.
            DispatchQueue.main.async { then(page) }
        }
    }

    func post(_ text: String, to sender: Int, then: @escaping @MainActor (String?) -> Void) {
        guard let view else { return then("The editor is closed.") }
        IFCEFPostToPage(view, text, Int32(sender)) { problem in
            DispatchQueue.main.async { then(problem) }
        }
    }
}
