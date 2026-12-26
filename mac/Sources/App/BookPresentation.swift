import AppKit
import ImageFlowBookPages

/// A book on the whole screen, without the editor around it: the presentation of the Electron app (desktop/presentation-windows.ts), whose page this is
/// (src/Presentation.tsx). The page turns the spreads and follows the book; it cannot edit. The page and its window go when the presentation ends.
///
/// The window covers its screen without a frame, and the menu bar and the Dock hide while it has the keys. It is not a full-screen window of macOS, which
/// would move to a Space of its own with an animation, there and back, and take the display beside it along.
@MainActor
final class BookPresentation: NSObject, NSWindowDelegate {
    /// One at a time: they all want the screen.
    private(set) static weak var current: BookPresentation?

    let window: PresentationWindow
    let view: NSView
    let page: PageChannel
    /// The sheet on show, as the page last said.
    private(set) var sheet: String

    private let engine: any EditorEngine & PresentationProviding
    private let editing: BookEditing
    /// `sheet`: the last on show. `problem`: why it ended without the user, in words for them.
    private var onEnd: ((_ sheet: String, _ problem: String?) -> Void)?
    private var hidesMenuBar = false

    init?(_ editing: BookEditing, engine: any EditorEngine & PresentationProviding, from sheet: String, title: String, on screen: NSScreen,
          onEnd: @escaping (_ sheet: String, _ problem: String?) -> Void) {
        let channel = PageChannel(), frame = NSRect(origin: .zero, size: screen.frame.size)
        guard let view = engine.makePresentationView(frame: frame, url: EditorPage.presentation(from: sheet), renderURL: BookPageServer.origin + "/",
                                                     sites: editing.sites.reachable, channel: channel, server: editing.pages.editor) else { return nil }
        (self.editing, self.engine, self.view, self.sheet, self.onEnd, page) = (editing, engine, view, sheet, onEnd, channel)
        window = PresentationWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        Self.current?.end()
        Self.current = self
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.animationBehavior = .none
        window.hasShadow = false
        // As the page behind its pictures.
        window.backgroundColor = NSColor(srgbRed: 17 / 255, green: 17 / 255, blue: 17 / 255, alpha: 1)
        window.title = title
        // Also over a book whose window is full-screen.
        window.collectionBehavior = .fullScreenAuxiliary
        window.contentView = view
        window.presentation = self
        window.delegate = self
        channel.observe(PageEventPresentation.self) { [weak self] state in
            guard let self else { return }
            if let spread = state.spread { self.sheet = spread }
            // Not under the channel, which has yet to say that it took this.
            if state.ended { Task { self.end() } }
        }
        channel.onChange = { [weak self, weak channel] connected in
            if !connected, channel?.hasEnded == true { Task { self?.end(problem: "The presentation has stopped. The book is not affected.") } }
        }
        editing.onBook = { [weak channel] in channel?.post(AppEventBookChanged.self, $0) }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        fit()
        QuietChecks.keepBack(window)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
    }

    var isEnded: Bool { onEnd == nil }

    /// Closes the window and its page. Safe to call again.
    func end(problem: String? = nil) {
        guard let onEnd else { return }
        self.onEnd = nil
        if Self.current === self { Self.current = nil }
        NotificationCenter.default.removeObserver(self)
        editing.onBook = nil
        showMenuBar()
        window.delegate = nil
        window.orderOut(nil)
        page.close()
        engine.closeEditorView(view)
        window.contentView = nil
        window.close()
        onEnd(sheet, problem)
    }

    func zoom(_ command: PageAsksPresentationZoom) { page.send(command, mustGo: true) { _ in } }

    // MARK: The window

    private func fit() { engine.presentationMoved(view, scale: window.backingScaleFactor) }
    func windowDidResize(_ notification: Notification) { fit() }
    func windowDidChangeBackingProperties(_ notification: Notification) { fit() }
    /// Its screen has another size, or is gone.
    @objc private func screensChanged() {
        if let screen = window.screen ?? NSScreen.main { window.setFrame(screen.frame, display: true) }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard !isEnded, !hidesMenuBar else { return }
        hidesMenuBar = true
        NSApp.presentationOptions.formUnion([.autoHideMenuBar, .autoHideDock])
    }
    func windowDidResignKey(_ notification: Notification) { showMenuBar() }
    private func showMenuBar() {
        guard hidesMenuBar else { return }
        hidesMenuBar = false
        NSApp.presentationOptions.subtract([.autoHideMenuBar, .autoHideDock])
    }
}

/// Never the main window: the menu bar and its commands stay those of the book it shows.
final class PresentationWindow: NSWindow {
    fileprivate weak var presentation: BookPresentation?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// ⌘W. A window without a frame has no close button, for which AppKit would look.
    override func performClose(_ sender: Any?) { presentation?.end() }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action == #selector(performClose(_:)) || super.validateMenuItem(item) }

    /// Escape is the page's (it takes back a zoom or the overview first), but not before there is one.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, presentation?.page.isConnected == false { presentation?.end() } else { super.sendEvent(event) }
    }
}

extension BookWindowController {
    /// At the end of the View menu, as in the Electron app.
    func installPresentation(menu: NSMenu) {
        guard engine is PresentationProviding, editing != nil else { return }
        menu.addItem(.separator())
        for (title, action, keys) in [("Presentation", #selector(togglePresentation), NSEvent.ModifierFlags.shift),
                                      ("Present from Beginning", #selector(presentFromBeginning), [.option, .shift])] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "w")
            item.keyEquivalentModifierMask = keys
            item.target = self
        }
    }

    @objc func togglePresentation() {
        if let bookPresentation { return bookPresentation.end() }
        guard let ids = sidebar.state?.ids, ids.indices.contains(requested) else { return NSSound.beep() }
        present(from: ids[requested])
    }
    @objc func presentFromBeginning() {
        guard let first = sidebar.state?.ids.first else { return NSSound.beep() }
        present(from: first)
    }

    /// Whether the toolbar's button does something now; nil: this window has none.
    var offersPresentation: Bool? { engine is PresentationProviding && editing != nil ? bookPresentation != nil || canPresent : nil }

    /// Not while an editor is open on the page, which the presentation would cover, nor under a question.
    private var canPresent: Bool {
        engine is PresentationProviding && editing != nil && sidebar.state?.ids.isEmpty == false && coordinator.ready && !coordinator.isFailed && !coordinator.isClosing
            && !pageHasEditor && window.attachedSheet == nil
    }

    /// Shows the book from this sheet on. False if it cannot now.
    @discardableResult
    func present(from sheet: String) -> Bool {
        if let bookPresentation {
            bookPresentation.window.makeKeyAndOrderFront(nil)
            return true
        }
        guard canPresent, sidebar.state?.ids.contains(sheet) == true, let editing, let engine = engine as? any EditorEngine & PresentationProviding,
              let screen = window.screen ?? NSScreen.main else { return false }
        // Enters what is being typed in a field of the window.
        window.makeFirstResponder(nil)
        bookPresentation = BookPresentation(editing, engine: engine, from: sheet, title: "Presentation — " + window.title, on: screen) { [weak self] in self?.presentationEnded($0, $1) }
        return bookPresentation != nil
    }

    /// The window is as it was, on the sheet that was shown last.
    private func presentationEnded(_ sheet: String, _ problem: String?) {
        bookPresentation = nil
        guard !coordinator.isClosing, window.isVisible else { return }
        if let problem { report(problem) }
        if let index = sidebar.state?.ids.firstIndex(of: sheet), index != requested { goToSheet(index) }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas.document)
    }

    /// ⇧W and ⌥⇧W, where no text takes them.
    func presents(_ event: NSEvent) -> Bool {
        let keys = event.modifierFlags.intersection([.shift, .option, .command, .control])
        guard event.charactersIgnoringModifiers?.lowercased() == "w", !event.isARepeat, keys == .shift || keys == [.shift, .option], canPresent else { return false }
        if keys == .shift { togglePresentation() } else { presentFromBeginning() }
        return true
    }

    /// What the menus offer because of a presentation; nil for what it does not concern. While it has the keys, nothing that opens a panel under it.
    func offersPresentation(_ item: NSMenuItem) -> Bool? {
        switch item.action {
        case #selector(togglePresentation):
            item.title = bookPresentation == nil ? "Presentation" : "End Presentation"
            return bookPresentation != nil || canPresent
        case #selector(presentFromBeginning): return bookPresentation == nil && canPresent
        case #selector(resetZoomToFit): return nil
        default: return bookPresentation?.window.isKeyWindow == true ? false : nil
        }
    }

    enum PresentationZoom: String { case zoomIn = "zoom-in", zoomOut = "zoom-out", zoomFit = "zoom-fit" }
    /// The zoom commands are the presentation's while it has the keys.
    func zoomsPresentation(_ command: PresentationZoom) -> Bool {
        guard let bookPresentation, bookPresentation.window.isKeyWindow else { return false }
        bookPresentation.zoom(PageAsksPresentationZoom(command: command.rawValue))
        return true
    }
}
