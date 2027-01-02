import AppKit
import ImageFlowBookPages
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowSettings
import ImageFlowWebPages
import WebKit

/// Shows books with the WebKit of macOS, as an iPad has to: the live sheet, the presentation and the previews, also those of the library's templates, and it asks templates there what they
/// declare. The user turns it on in Settings (`NativeSettings.showsBooksWithWebKit`).
///
/// What decides about a book or leaves the app stays with the embedded Chromium: PDFs, which WebKit lays out in its own way (`WebHiddenPages.print`), and with them the Book check and the drawings for
/// agents, which have to say what a PDF will show: text breaks at other words in WebKit. So Chromium starts with the first of these (`CEFHiddenPages`) and not with the app.
///
/// The two reach the app at addresses of their own (`PageOrigins`), as WebKit lets no app answer `https`: a book that is shown is at one, a copy that is checked or printed at the other.
@MainActor
final class WebKitEngine: EditorEngine {
    /// The previews that are kept are those of this version (`PreviewCache`): macOS brings another one with an update.
    let name = "WebKit " + (Bundle(for: WKWebView.self).object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
    let origins = PageOrigins.app
    private let chromium = CEFEngine()
    /// The Web Inspector of Safari may look into the pages of a development build.
    #if IMAGEFLOW_RELEASE
    private static let isInspectable = false
    #else
    private static let isInspectable = true
    #endif

    /// What Chromium needs of `NSApplication` has to be there before that is first used. The rest starts when it is needed.
    func start() throws { chromium.prepare() }
    func stop() { chromium.stop() }
    func makeHiddenPages() -> HiddenPageHost { chromium.makeHiddenPages() }
    func makeDeclarationPages() -> HiddenPageHost { WebHiddenPages(on: WebStage()) }
    func makePreviewPages() -> HiddenPageHost? { WebHiddenPages(on: WebStage()) }

    func makeEditorView(frame: NSRect, url: String, renderURL: String?, sites: ReachableSites?, channel: PageChannel, server: EditorAnswer?) -> NSView? {
        WebSheetView(frame: frame, url: url, frames: renderURL, sites: sites, channel: channel, isInspectable: Self.isInspectable, answer: server ?? { _, _ in nil })
    }
    func makePresentationView(frame: NSRect, url: String, renderURL: String, sites: ReachableSites, channel: PageChannel, server: @escaping EditorAnswer) -> NSView? {
        let view = WebSheetView(frame: frame, url: url, frames: renderURL, sites: sites, channel: channel, isInspectable: Self.isInspectable, answer: server)
        view.fillsWindow = true
        return view
    }
    func fit(_ view: NSView, scale: CGFloat) { (view as? WebSheetView)?.fit(scale: scale) }
    func setActive(_ view: NSView, _ active: Bool) { (view as? WebSheetView)?.setShown(active) }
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
    func page(in view: NSView) -> (any EditorPageView)? { view as? WebSheetView }
    /// Each frame has WebKit's own way to the app already.
    func exposeChannelToFrames(_ view: NSView) {}

    private func page(_ view: NSView) throws -> WebEditorPage {
        guard let view = view as? WebSheetView else { throw EditorError("The editor is closed.") }
        return view.page
    }
}
