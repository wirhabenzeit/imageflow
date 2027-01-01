import AppKit

/// `webKit`: the user has books shown by it.
@MainActor
func makeEditorEngine(webKit: Bool = false) -> any EditorEngine { webKit ? WebKitEngine() : CEFEngine() }

#if !IMAGEFLOW_RELEASE
enum EditorPresentation {
    /// Lets in-app zoom tests pin a Retina backing scale regardless of the host display.
    @MainActor static var backingScale: CGFloat?
}
#endif

/// The editor's view lies over its sheet on the canvas.
extension EditorBridge {
    func prepareEditor(_ view: NSView, container: NSView, rect: CGRect) {
        if container.superview == nil { canvas.document.addSubview(container) }
        if container.frame != rect { container.frame = rect }
        if view.frame != container.bounds { view.frame = container.bounds }
        #if IMAGEFLOW_RELEASE
        engine.fit(view, scale: canvas.magnification * bookWindow.backingScaleFactor)
        #else
        engine.fit(view, scale: canvas.magnification * (EditorPresentation.backingScale ?? bookWindow.backingScaleFactor))
        #endif
    }

    func setEditorVisible(_ view: NSView, _ visible: Bool) {
        engine.setActive(view, visible)
        view.alphaValue = visible ? 1 : 0
    }

    func placeBrowser() {
        // What could not be saved of a sheet that is gone lies over the one that is selected now.
        guard active != nil, let index = activeIndex ?? workspace.requestedIndex, let browser, let container = editorContainer,
              canvas.document.sheetFrames.indices.contains(index) else { return }
        prepareEditor(browser, container: container, rect: canvas.document.sheetFrames[index])
    }

    func expectedEditorFrame(for index: Int) -> NSRect {
        canvas.document.sheetFrames.indices.contains(index) ? canvas.document.sheetFrames[index] : .zero
    }
}
