#if os(macOS)
import AppKit
import ImageFlowOpenBook
import ImageFlowPageChannel
import WebKit

/// A page over a sheet of the canvas. As the embedded Chromium's surface, it is measured in the page's own points: the page is laid out 1200 wide whatever the zoom of the canvas,
/// or, where it is a window by itself, as large as that.
///
/// A view that the canvas zooms would only be stretched. So the web view inside is as large as the sheet is on the screen, and its page is zoomed by as much.
@MainActor
public final class WebSheetView: NSView {
    public private(set) var page: WebEditorPage!
    public var fillsWindow = false
    /// Undoes the zoom of the canvas for what is in it.
    private let lens = NSView()
    private var zoom: CGFloat = 0, wanted: CGFloat = 1, settling: DispatchWorkItem?
    /// By how much the page may be higher or lower than its sheet, in its own points: half a point of the screen.
    public var slack: CGFloat { max(1, 0.5 / zoom + 0.01) }
    /// Pixels of the screen for a point of the page.
    public private(set) var density: CGFloat = 2
    /// The largest side of the web view, in points of the screen: beyond, the sheet is stretched.
    private static let longest: CGFloat = 6000
    /// The least zoom of the page. Before macOS 27 WebKit draws no letter smaller than 9 points of the web view, whatever the zoom of its page: the letters of a sheet that was zoomed
    /// out were larger than its boxes allow, and its lines broke at other words. There the page is never smaller than it is laid out, and the view shrinks its picture.
    static var leastZoom: CGFloat = ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 ? 1 : 0

    public init(frame: NSRect, url: String, frames: String?, sites: ReachableSites?, channel: PageChannel, answer: @escaping @Sendable (_ url: String, _ upload: HiddenPageUpload?) async -> HiddenPageResponse?) {
        super.init(frame: frame)
        wantsLayer = true
        // Until there is a page the canvas shows the sheet.
        page = WebEditorPage(url: url, frames: frames, sites: sites, channel: channel, answer: answer) { SheetWebView(frame: .zero, configuration: $0) }
        lens.addSubview(page.web)
        addSubview(lens)
        fit(scale: 2)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    public override var isFlipped: Bool { true }

    /// `scale`: pixels of the screen for a point of the view's frame.
    public func fit(scale: CGFloat) {
        guard frame.width >= 1, frame.height >= 1 else { return }
        let backing = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let layout = fillsWindow ? NSSize(width: floor(frame.width), height: floor(frame.height)) : NSSize(width: 1200, height: floor(1200 * frame.height / frame.width + 1e-6))
        density = scale * frame.width / layout.width
        wanted = max(Self.leastZoom, min(density / backing, Self.longest / max(layout.width, layout.height)))
        // A new frame has scaled the bounds that were set before, and scaling back leaves a trace.
        func isLayout(_ size: NSSize) -> Bool { abs(size.width - layout.width) < 0.01 && abs(size.height - layout.height) < 0.01 }
        let isOther = !isLayout(bounds.size) || !isLayout(lens.frame.size)
        if isOther {
            bounds = NSRect(origin: .zero, size: layout)
            lens.frame = NSRect(origin: .zero, size: layout)
        }
        settling?.cancel()
        guard !isOther, zoom > 0 else { return settle() }
        guard abs(wanted - zoom) * bounds.width > 0.5 else { return }
        // Stretched while the zoom moves, and drawn anew once it pauses.
        let next = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.settle() } }
        settling = next
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: next)
    }
    private func settle() {
        // WebKit cuts a view to whole points, and the page would be laid out narrower than its sheet. Whole ones across, so the page has all of its width; what is left over is in the height.
        zoom = max(1, (bounds.width * wanted).rounded()) / bounds.width
        lens.bounds = NSRect(x: 0, y: 0, width: bounds.width * zoom, height: bounds.height * zoom)
        page.web.frame = NSRect(x: 0, y: 0, width: (bounds.width * zoom).rounded(), height: max(1, (bounds.height * zoom).rounded()))
        page.web.pageZoom = zoom
    }

    // MARK: Events that come to the view itself: from a check, a click of before the page was there, and the end of a drag.

    private var isPassing = false
    private func pass(_ event: NSEvent, _ send: (NSEvent) -> Void) {
        // What the page leaves alone comes back up from the web view.
        guard !isPassing else { return }
        isPassing = true
        defer { isPassing = false }
        send(event)
    }
    public override func mouseDown(with event: NSEvent) {
        pass(event) {
            window?.makeFirstResponder(page.web)
            page.web.mouseDown(with: $0)
        }
    }
    public override func mouseUp(with event: NSEvent) { pass(event, page.web.mouseUp) }
    public override func mouseDragged(with event: NSEvent) { pass(event, page.web.mouseDragged) }
    public override func mouseMoved(with event: NSEvent) { pass(event, page.web.mouseMoved) }
    public override func rightMouseDown(with event: NSEvent) { pass(event, page.web.rightMouseDown) }
    public override func rightMouseUp(with event: NSEvent) { pass(event, page.web.rightMouseUp) }
    /// A key that the page leaves alone ends here, and does not go on to the canvas: the page asks for what the app is to do with one.
    public override func keyDown(with event: NSEvent) {}
    public override func keyUp(with event: NSEvent) {}
    /// The canvas gets the wheel and the pinch before any view does (`EditorBridge.startEventMonitors`).
    public override func scrollWheel(with event: NSEvent) {}

    public func click(at point: CGPoint) {
        guard let window else { return }
        window.makeFirstResponder(page.web)
        let place = convert(point, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else { continue }
            if type == .leftMouseDown { page.web.mouseDown(with: event) } else { page.web.mouseUp(with: event) }
        }
    }
    /// AppKit draws nothing of a web view into a bitmap: whoever asks takes another picture then.
    public override func bitmapImageRepForCachingDisplay(in rect: NSRect) -> NSBitmapImageRep? { nil }
}

/// The web view of a sheet, as a part of the book's window.
private final class SheetWebView: WKWebView {
    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        // What is dropped on a sheet is the canvas's.
        unregisterDraggedTypes()
        // Behind another app's windows an edit is still drawn, and pictured for the preview: an agent's, say. Without this private setting it is once the window is seen again.
        let name = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if let method = class_getInstanceMethod(WKWebView.self, name) {
            typealias Set = @convention(c) (WKWebView, Selector, Bool) -> Void
            unsafeBitCast(method_getImplementation(method), to: Set.self)(self, name, false)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func registerForDraggedTypes(_ types: [NSPasteboard.PasteboardType]) {}

    // MARK: Undo of what is typed

    /// The window's is the book's, whose changes these are not.
    private let typing = UndoManager()
    override var undoManager: UndoManager? { typing }
    /// Edit › Undo while a text is typed (`BookDocumentWindow.undoBook`).
    @objc func undo(_ sender: Any?) { if typing.canUndo { typing.undo() } else { NSSound.beep() } }
    @objc func redo(_ sender: Any?) { if typing.canRedo { typing.redo() } else { NSSound.beep() } }

    // MARK: Keys and menus

    /// The page gets a shortcut before the menus do, but for those that no text and no page has a use for.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.contains(.command), NSApp.mainMenu.map({ Self.owns($0, event) }) == true { return false }
        return super.performKeyEquivalent(with: event)
    }
    private static let editing: Set<String> = ["undo:", "redo:", "undoBook:", "redoBook:", "cut:", "copy:", "paste:", "pasteAsPlainText:", "pasteAsRichText:", "selectAll:", "delete:"]
    private static func owns(_ menu: NSMenu, _ event: NSEvent) -> Bool {
        let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control], pressed = event.modifierFlags.intersection(relevant), key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        return menu.items.contains { item in
            if let below = item.submenu { return owns(below, event) }
            guard !item.isHidden, !item.keyEquivalent.isEmpty, item.keyEquivalent.lowercased() == key, let action = item.action else { return false }
            var wanted = item.keyEquivalentModifierMask.intersection(relevant)
            if item.keyEquivalent != item.keyEquivalent.lowercased() { wanted.insert(.shift) }
            return wanted == pressed && !editing.contains(NSStringFromSelector(action))
        }
    }
    /// For a text. Everywhere else the page asks for a menu of the app's. What WebKit offers of a page means nothing in a book.
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let foreign = ["Reload", "GoBack", "GoForward", "Stop", "OpenLink", "DownloadLinkedFile", "OpenImageInNewWindow", "DownloadImage", "OpenFrameInNewWindow", "OpenMediaInNewWindow", "DownloadMedia", "PrintFrame", "SearchWeb"]
        for item in menu.items { if let name = item.identifier?.rawValue, foreign.contains(where: { name.contains($0) }) { menu.removeItem(item) } }
        while let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
        while let first = menu.items.first, first.isSeparatorItem { menu.removeItem(first) }
    }
}
#endif
