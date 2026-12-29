import AppKit
import ImageFlowOpenBook
import ImageFlowPageChannel

/// The live surface shares the sheet's document coordinates. AppKit handles
/// scrolling and zoom. Only a resolution change requires a new Chromium paint.
extension CEFEngine {
    func fit(_ view: NSView, scale: CGFloat) { IFUpdateSurface(view, scale) }
    func setActive(_ view: NSView, _ active: Bool) { IFSetSurfaceActive(view, active) }
    func focus(_ view: NSView) { view.window?.makeFirstResponder(view) }
    func handlesWheel(_ view: NSView, _ event: NSEvent) -> Bool { IFSurfaceHandleWheel(view, event) }
    func endDrag(_ view: NSView) {
        guard let window = view.window, let up = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -10_000, y: -10_000), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0) else { return }
        view.mouseUp(with: up)
    }
    func dismissPopup(_ view: NSView) { IFDismissPopup(view) }

    func makePresentationView(frame: NSRect, url: String, renderURL: String, sites: ReachableSites, channel: PageChannel, server: @escaping EditorAnswer) -> NSView? {
        guard let view = makeEditorView(frame: frame, url: url, renderURL: renderURL, sites: sites, channel: channel, server: server) else { return nil }
        IFSurfaceFillsWindow(view)
        IFSetSurfaceActive(view, true)
        return view
    }
}
