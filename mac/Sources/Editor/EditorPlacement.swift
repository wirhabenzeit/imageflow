import AppKit

/// `webKit`: the user has books shown by it. Where the WebKit of this system cannot keep a template from the network, Chromium shows them all the same.
@MainActor
func makeEditorEngine(webKit: Bool = false) -> any EditorEngine { webKit && WebKitEngine.isAvailable ? WebKitEngine() : CEFEngine() }

extension BookWindowController {
    func prepareEditor(_ view: NSView, container: NSView, rect: CGRect) {
        if container.superview == nil { canvas.document.addSubview(container) }
        if container.frame != rect { container.frame = rect }
        if view.frame != container.bounds { view.frame = container.bounds }
        #if IMAGEFLOW_RELEASE
        engine.fit(view, scale: canvas.magnification * bookWindow.backingScaleFactor)
        #else
        engine.fit(view, scale: canvas.magnification * (TestControl.backingScale ?? bookWindow.backingScaleFactor))
        #endif
    }

    func setEditorVisible(_ view: NSView, _ visible: Bool) {
        engine.setActive(view, visible)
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
