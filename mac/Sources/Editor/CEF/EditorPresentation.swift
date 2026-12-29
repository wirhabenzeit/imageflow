import AppKit
import ImageFlowPageChannel

/// The live surface shares the sheet's document coordinates. AppKit handles
/// scrolling and zoom. Only a resolution change requires a new Chromium paint.
@MainActor
final class EditorPresentation {
    #if !IMAGEFLOW_RELEASE
    /// Lets in-app zoom tests pin a Retina backing scale regardless of the host display.
    static var backingScale: CGFloat?
    #endif

    func handlePopupWheel(_ view: NSView, _ event: NSEvent) -> Bool {
        IFSurfaceHandleWheel(view, event)
    }
    func dismissPopup(_ view: NSView) { IFDismissPopup(view) }
}

extension BookWindowController {
    func prepareEditor(_ view: NSView, container: NSView, rect: CGRect) {
        if container.superview == nil { canvas.document.addSubview(container) }
        if container.frame != rect { container.frame = rect }
        if view.frame != container.bounds { view.frame = container.bounds }
        #if IMAGEFLOW_RELEASE
        IFUpdateSurface(view, canvas.magnification * bookWindow.backingScaleFactor)
        #else
        IFUpdateSurface(view, canvas.magnification * (EditorPresentation.backingScale ?? bookWindow.backingScaleFactor))
        #endif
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
}

extension CEFEngine {
    func makePresentationView(frame: NSRect, url: String, renderURL: String, sites: ReachableSites, channel: PageChannel, server: @escaping EditorAnswer) -> NSView? {
        guard let view = makeEditorView(frame: frame, url: url, renderURL: renderURL, sites: sites, channel: channel, server: server) else { return nil }
        IFSurfaceFillsWindow(view)
        IFSetSurfaceActive(view, true)
        return view
    }
    func presentationMoved(_ view: NSView, scale: CGFloat) { IFUpdateSurface(view, scale) }
}
