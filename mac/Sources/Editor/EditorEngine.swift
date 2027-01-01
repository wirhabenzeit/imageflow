import AppKit
import ImageFlowAppSupport
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPageChannel

/// Answers a request of the editor's page or its frames; nil refuses it.
typealias EditorAnswer = @Sendable (_ url: String, _ upload: HiddenPageUpload?) async -> HiddenPageResponse?

/// An editor engine that can present a book on the whole screen (BookPresentation.swift).
@MainActor
protocol PresentationProviding {
    /// The page at `url` in a view that fills a window, sharp on its screen. The rest is as for `EditorEngine.makeEditorView`, and `closeEditorView` closes it.
    func makePresentationView(frame: NSRect, url: String, renderURL: String, sites: ReachableSites, channel: PageChannel, server: @escaping EditorAnswer) -> NSView?
}

/// The embedded browser that runs the React editor over the selected sheet and renders sheet previews.
/// The embedded Chromium is one (`CEFEngine`), the other shows books with the WebKit of macOS (`WebKitEngine`); `makeEditorEngine` chooses.
@MainActor
protocol EditorEngine: AnyObject, HiddenPageProviding, PresentationProviding {
    var name: String { get }
    /// Called once before `NSApplication.shared` is first used. Throws why the engine cannot run.
    func start() throws
    /// The editor at `url`, whose render frames come from the origin of `renderURL`. Like every view the engine
    /// makes, it navigates only where `NavigationRule` allows and opens no popups or downloads. `channel` becomes the way
    /// to its page and back; closing it when the view closes is the caller's. `sites`: its pages load nothing but what the app serves and these
    /// (`EditorRequestRule`); nil leaves that to the pages' own security policies. `server` answers what is at `origins`, off the main thread; nil for a blank page.
    func makeEditorView(frame: NSRect, url: String, renderURL: String?, sites: ReachableSites?, channel: PageChannel, server: EditorAnswer?) -> NSView?
    /// Takes an editor view `makeEditorView` made out of the window and closes its browser; the page is gone with it.
    func closeEditorView(_ view: NSView)
    /// The view has another frame, or the canvas around it another zoom. `scale`: pixels of the screen for a point of the frame. Afterwards the view's own coordinates are the page's.
    func fit(_ view: NSView, scale: CGFloat)
    /// Whether what the page paints is shown.
    func setActive(_ view: NSView, _ active: Bool)
    /// Gives the page the keys.
    func focus(_ view: NSView)
    /// Whether an open list of the page took the wheel.
    func handlesWheel(_ view: NSView, _ event: NSEvent) -> Bool
    /// The app has taken a drag from the page: for it, the button is up, far from its sheet.
    func endDrag(_ view: NSView)
    /// Closes an open list of the page.
    func dismissPopup(_ view: NSView)
    /// A left click at a point in the view's top-left coordinates.
    func click(_ view: NSView, at point: CGPoint)
    /// Evaluates a JavaScript expression (awaiting a promise) and returns its string value, or JSON for others.
    func evaluate(_ view: NSView, _ expression: String) async throws -> String?
    /// The page in a view that the engine made, for what needs no AppKit: its picture, and the end of what an input method has under way.
    func page(in view: NSView) -> (any EditorPageView)?
    func stop()
    /// Gives every frame the page has now the means to call the app, which only the page has otherwise. For checks.
    func exposeChannelToFrames(_ view: NSView)
}

extension EditorEngine {
    /// A renderer for full-resolution previews. They are drawn in hidden pages of `source`, which is where the book's previews are drawn: in no engine but that one. The text and the hairlines are
    /// made for the display that `window` is on.
    func makePreviewRenderer(window: NSWindow, source: PreviewSource) -> HiddenPagePreviewRenderer {
        let scale: @MainActor () -> Double = { Double(window.backingScaleFactor) }
        #if IMAGEFLOW_RELEASE
        return HiddenPagePreviewRenderer(source: source, scale: scale)
        #else
        return HiddenPagePreviewRenderer(source: source, scale: scale, detailScale: { EditorPresentation.backingScale.map(Double.init) ?? scale() })
        #endif
    }
}
