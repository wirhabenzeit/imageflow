import AppKit

/// The live surface shares the sheet's document coordinates. AppKit handles
/// scrolling and zoom. Only a resolution change requires a new Chromium paint.
@MainActor
final class EditorPresentation {
    func handlePopupWheel(_ view: NSView, _ event: NSEvent) -> Bool {
        IFSurfaceHandleWheel(view, event)
    }
    func dismissPopup(_ view: NSView) { IFDismissPopup(view) }
    let usesDocumentSurface = true
    /// Whether AppKit can draw what the editor shows into a bitmap.
    static let isDrawnHere = true
    let isRevealing = false
    var onRevealed: (() -> Void)?
}

extension BookWindowController {
    func prepareEditor(_ view: NSView, container: NSView, rect: CGRect) {
        if container.superview == nil { canvas.document.addSubview(container) }
        if container.frame != rect { container.frame = rect }
        if view.frame != container.bounds { view.frame = container.bounds }
        IFUpdateSurface(view, canvas.magnification * (TestControl.backingScale ?? window.backingScaleFactor))
    }

    func setEditorVisible(_ view: NSView, _ visible: Bool) {
        IFSetSurfaceActive(view, visible)
        view.alphaValue = visible ? 1 : 0
    }

    func placeBrowser() {
        guard let active, let browser, let container = editorContainer,
              canvas.document.sheetFrames.indices.contains(active) else { return }
        prepareEditor(browser, container: container, rect: canvas.document.sheetFrames[active])
    }

    func expectedEditorFrame(for index: Int) -> NSRect {
        canvas.document.sheetFrames.indices.contains(index) ? canvas.document.sheetFrames[index] : .zero
    }

    // There is no pending zoom transform on the document surface.
    func clearZoomTransform() {}
    func settleEditorZoom() {}
}

extension CEFEngine: PresentationProviding {
    func makePresentationView(frame: NSRect, url: String, renderURL: String, sites: ReachableSites, channel: PageChannel, server: @escaping EditorAnswer) -> NSView? {
        guard let view = makeEditorView(frame: frame, url: url, renderURL: renderURL, sites: sites, channel: channel, server: server) else { return nil }
        IFSurfaceFillsWindow(view)
        IFSetSurfaceActive(view, true)
        return view
    }
    func presentationMoved(_ view: NSView, scale: CGFloat) { IFUpdateSurface(view, scale) }
}
