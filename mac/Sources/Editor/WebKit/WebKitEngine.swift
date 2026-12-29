import AppKit
import ImageFlowBookPages
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowWebPages
import WebKit

/// Shows books with the WebKit of macOS, as an iPad has to: the live sheet, the presentation and the previews. What decides about a book or leaves the app stays with the embedded
/// Chromium: what a template declares, the Book check, PDFs, and the drawings for agents. The user turns it on in Settings (`NativeSettings.showsBooksWithWebKit`).
///
/// The two reach the app at addresses of their own (`PageOrigins`), as WebKit lets no app answer `https`: a book that is shown is at one, a copy that is checked or printed at the other.
@MainActor
final class WebKitEngine: EditorEngine {
    /// The previews that are kept are those of this version (`PreviewCache`): macOS brings another one with an update.
    let name = "WebKit " + (Bundle(for: WKWebView.self).object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
    let origins = PageOrigins.app
    static var isAvailable: Bool { WebHiddenPages.isAvailable }
    private let chromium = CEFEngine()

    func start() throws { try chromium.start() }
    func stop() { chromium.stop() }
    func makeHiddenPages() -> HiddenPageHost { chromium.makeHiddenPages() }
    func makePreviewPages() -> HiddenPageHost? { WebHiddenPages(on: WebStage()) }
    /// Over whichever pages the source has: those of the library's templates are Chromium's.
    func makePreviewRenderer(window: NSWindow, source: PreviewSource) async throws -> PreviewRenderer { try await chromium.makePreviewRenderer(window: window, source: source) }

    func makeEditorView(frame: NSRect, url: String, renderURL: String?, sites: ReachableSites?, channel: PageChannel, server: EditorAnswer?) -> NSView? {
        WebSheetView(frame: frame, url: url, frames: renderURL, sites: sites, channel: channel, answer: server ?? { _, _ in nil })
    }
    func makePresentationView(frame: NSRect, url: String, renderURL: String, sites: ReachableSites, channel: PageChannel, server: @escaping EditorAnswer) -> NSView? {
        let view = WebSheetView(frame: frame, url: url, frames: renderURL, sites: sites, channel: channel, answer: server)
        view.fillsWindow = true
        return view
    }
    func fit(_ view: NSView, scale: CGFloat) { (view as? WebSheetView)?.fit(scale: scale) }
    /// The page has painted the sheet before it says that it is open.
    func setActive(_ view: NSView, _ active: Bool) {}
    func focus(_ view: NSView) { if let view = view as? WebSheetView { view.window?.makeFirstResponder(view.page.web) } }
    /// WebKit goes by the button of the mouse itself, which is still down.
    func endDrag(_ view: NSView) {
        guard let page = (view as? WebSheetView)?.page else { return }
        Task { _ = try? await page.evaluate("void window.dispatchEvent(new PointerEvent('pointercancel'))") }
    }
    /// WebKit's own menus are the system's, which take the wheel and close by themselves.
    func handlesWheel(_ view: NSView, _ event: NSEvent) -> Bool { false }
    func dismissPopup(_ view: NSView) {}
    func closeEditorView(_ view: NSView) {
        (view as? WebSheetView)?.page.close()
        view.removeFromSuperview()
    }
    func click(_ view: NSView, at point: CGPoint) { (view as? WebSheetView)?.click(at: point) }
    func evaluate(_ view: NSView, _ expression: String) async throws -> String? { try await page(view).evaluate(expression) }
    func captureLiveSheet(_ view: NSView, rect: CGRect) async throws -> Data {
        guard let sheet = view as? WebSheetView else { throw EditorError("The editor is closed.") }
        guard abs(rect.minX) <= 1, abs(rect.minY) <= 1, abs(rect.width - view.bounds.width) <= 1, abs(rect.height - view.bounds.height) <= sheet.slack else {
            throw EditorError("The live sheet does not fill the editor view.")
        }
        // As large as the embedded Chromium's.
        return try await sheet.page.picture(width: Int(view.bounds.width * min(max(sheet.density, 2), 3)))
    }
    /// Each frame has WebKit's own way to the app already.
    func exposeChannelToFrames(_ view: NSView) {}

    private func page(_ view: NSView) throws -> WebEditorPage {
        guard let view = view as? WebSheetView else { throw EditorError("The editor is closed.") }
        return view.page
    }
}
