import AppKit
import ImageFlowUI
import SwiftUI

/// The windows in which texts of one book are edited, each text in one (desktop/markdown-windows.ts).
@MainActor
final class TextEditors {
    private weak var book: BookWindowController?
    private(set) var windows: [String: TextEditorWindow] = [:]
    private var opening: Set<String> = []
    /// Linked originals that the user chose to edit where they are.
    private var allowed: Set<String> = []

    init(_ book: BookWindowController) { self.book = book }

    /// Edit Text…: brings the window of the text to the front, or opens one. `isAllowed`: the user has just made or chosen the text.
    func edit(_ id: String) {
        if let window = windows[id] { return window.showWindow(nil) }
        guard let book, let editing = book.editing, opening.insert(id).inserted else { return }
        Task { [weak self] in
            do {
                // What is being typed for it on the page is to be in the text.
                if let problem = await book.settlePage() { throw BookEditing.SourceFailure(errorDescription: problem) }
                let text = BookText(id, in: editing)
                if try await self?.mayOpen(text, editing) == true {
                    let (place, contents) = (try await text.place(), try await text.read())
                    if let self, book.editing === editing, !book.coordinator.isClosing { show(text, place, contents) }
                }
            } catch { book.alertSheet("This text cannot be edited", detail: error.localizedDescription) }
            self?.opening.remove(id)
        }
    }
    /// Asks what is to become of a text whose original is outside the book.
    private func mayOpen(_ text: BookText, _ editing: BookEditing) async throws -> Bool {
        let place = try await text.place()
        guard let path = place.linkedPath, let book, !allowed.contains(text.id) else { return true }
        let alert = NSAlert(), isAway = try await text.isAway()
        if isAway {
            alert.messageText = "The original of “\(place.name)” is not on this Mac"
            alert.informativeText = "The book shows and prints its own copy of the text, which can’t be edited. Copy into Book makes that copy a text of this book, which no longer follows the original."
            for title in ["Copy into Book", "Cancel"] { alert.addButton(withTitle: title) }
        } else {
            alert.messageText = "Edit the original of “\(place.name)”?"
            alert.informativeText = path + "\n\nThis file is outside the book, and other programs may use it. Edit Original changes the file itself. Copy into Book First edits a copy in this book, which no longer follows the original."
            for title in ["Edit Original", "Copy into Book First", "Cancel"] { alert.addButton(withTitle: title) }
        }
        let answer = await withCheckedContinuation { continuation in alert.beginSheetModal(for: book.window) { continuation.resume(returning: $0) } }
        switch (isAway, answer) {
        case (false, .alertFirstButtonReturn): allowed.insert(text.id)
        case (true, .alertFirstButtonReturn), (false, .alertSecondButtonReturn):
            guard let words = try await editing.copyIntoBook(["markdown:" + text.id]) else { return false }
            book.report(words)
        default: return false
        }
        return true
    }
    private func show(_ text: BookText, _ place: BookText.Place, _ contents: String) {
        let model = MarkdownEditorModel(name: place.name, linkedPath: place.linkedPath, dialect: place.dialect, text: contents,
                                        storage: .init(read: { try await text.read() }, write: { try await text.write($1, over: $0) }))
        let window = TextEditorWindow(model, text, of: book)
        window.onClose = { [weak self] in self?.windows[text.id] = nil }
        window.window?.cascadeTopLeft(from: book.map { NSPoint(x: $0.window.frame.minX + 60 + CGFloat(windows.count % 6) * 24, y: $0.window.frame.maxY - 60 - CGFloat(windows.count % 6) * 24) } ?? .zero)
        windows[text.id] = window
        window.showWindow(nil)
    }

    /// The book changed: a text may have changed, or have another name.
    func refresh() { for window in windows.values { window.look() } }
    /// Saves what is typed in them, as far as that goes now: with the book.
    func save() async { for window in windows.values { _ = await window.model.settle() } }
    /// Before the book closes. False if something typed is not saved: that window is then in front, and says why. `isLast`: nothing more is typed from now on.
    func settle(isLast: Bool) async -> Bool {
        if isLast { for window in windows.values { window.model.isLocked = true } }
        for window in windows.values {
            guard await window.mayClose() else {
                unlock()
                return false
            }
        }
        return true
    }
    func unlock() { for window in windows.values { window.model.isLocked = false } }
    /// The book is closed.
    func end() { for window in windows.values { window.endAndClose() } }
}

/// One of them. The window is AppKit's, as the app has no scenes; all that is in it but the text view is `MarkdownEditorView`.
@MainActor
final class TextEditorWindow: NSWindowController, NSWindowDelegate {
    let model: MarkdownEditorModel
    let textView: MarkdownTextView
    var onClose: (() -> Void)?
    private let text: BookText
    private weak var book: BookWindowController?
    private var polling: Timer?
    private var isAsking = false, isDone = false

    init(_ model: MarkdownEditorModel, _ text: BookText, of book: BookWindowController?) {
        (self.model, self.text, self.book) = (model, text, book)
        let window = EditorPanelWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 720), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.menuBar = (book?.window as? BookDocumentWindow)?.menuBar
        textView = MarkdownTextView(model)
        super.init(window: window)
        (window.isReleasedWhenClosed, window.isRestorable, window.minSize, window.delegate) = (false, false, NSSize(width: 680, height: 420), self)
        window.toolbarStyle = .unifiedCompact
        let host = NSHostingController(rootView: MarkdownEditorView(model: model) { MarkdownSourceView(model: model, view: textView) })
        host.sizingOptions = []
        host.sceneBridgingOptions = [.toolbars]
        window.contentViewController = host
        window.setContentSize(NSSize(width: 1060, height: 720))
        QuietChecks.keepBack(window)
        model.onChange = { [weak self] in self?.showState() }
        showState()
        // An original outside the book is watched by nobody else as soon as this.
        polling = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        window?.makeFirstResponder(textView)
    }
    private func showState() {
        guard let window else { return }
        window.title = model.name
        window.subtitle = book?.window.title ?? ""
        window.isDocumentEdited = model.isEdited
    }
    /// Whether the text is another one outside, or has another name.
    func look() {
        guard !isLooking, !isDone else { return }
        isLooking = true
        Task {
            if let place = try? await text.place() {
                if model.name != place.name { model.name = place.name }
                if model.linkedPath != place.linkedPath { model.linkedPath = place.linkedPath }
                if model.dialect != place.dialect { model.dialect = place.dialect }
            }
            await model.refresh()
            isLooking = false
        }
    }
    private var isLooking = false

    /// ⌘S.
    @objc func saveDocument(_ sender: Any?) { Task { await model.save() } }

    /// Saves what is typed. If that does not go, asks. True if the window may go.
    func mayClose() async -> Bool {
        textView.breakUndoCoalescing()
        if await model.settle() { return true }
        guard let window, !isAsking else { return false }
        isAsking = true
        defer { isAsking = false }
        window.makeKeyAndOrderFront(nil)
        for sheet in window.sheets { window.endSheet(sheet) }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(model.name)” is not saved"
        alert.informativeText = model.conflict != nil ? "The file changed outside ImageFlow. Go back to choose which version to keep, or discard what you typed." : (model.problem ?? "The text could not be saved.") + " Go back to try again, or discard what you typed."
        alert.addButton(withTitle: "Return to Text")
        alert.addButton(withTitle: "Discard Changes").hasDestructiveAction = true
        let answer = await withCheckedContinuation { continuation in alert.beginSheetModal(for: window) { continuation.resume(returning: $0) } }
        guard answer == .alertSecondButtonReturn else { return false }
        return true
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isDone { return true }
        Task { if await mayClose() { endAndClose() } }
        return false
    }
    func endAndClose() {
        guard !isDone else { return }
        isDone = true
        polling?.invalidate()
        model.end()
        if let window { for sheet in window.sheets { window.endSheet(sheet) } }
        close()
        onClose?()
    }
    func windowDidBecomeKey(_ notification: Notification) { look() }
}

/// The menu bar of its book, whose Undo asks the window: here it is about the text.
private final class EditorPanelWindow: NSWindow {
    var menuBar: NSMenu?
    override func becomeMain() {
        super.becomeMain()
        if let menuBar { MainMenu.show(menuBar) }
    }
    @objc func undoBook(_ sender: Any?) { undoManager?.undo() }
    @objc func redoBook(_ sender: Any?) { undoManager?.redo() }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool { offers(item) ?? super.validateMenuItem(item) }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool { offers(item) ?? super.validateUserInterfaceItem(item) }
    private func offers(_ item: NSValidatedUserInterfaceItem) -> Bool? {
        let isUndo = item.action == #selector(undoBook(_:))
        guard isUndo || item.action == #selector(redoBook(_:)) else { return nil }
        (item as? NSMenuItem)?.title = isUndo ? undoManager?.undoMenuItemTitle ?? "Undo" : undoManager?.redoMenuItemTitle ?? "Redo"
        return (isUndo ? undoManager?.canUndo : undoManager?.canRedo) ?? false
    }
}

/// The text itself: the system's text view, for its find bar, spelling and Undo, which SwiftUI's `TextEditor` does not offer (no find bar before a scene's, and no way to keep the line ends of a file).
final class MarkdownTextView: NSTextView, NSTextViewDelegate {
    private let model: MarkdownEditorModel
    private var shown = 0
    /// Typed lines end as those of the file do.
    private let usesReturn: Bool

    init(_ model: MarkdownEditorModel) {
        self.model = model
        usesReturn = model.text.contains("\r\n")
        let storage = NSTextStorage(), layout = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        (isRichText, allowsUndo, usesFindBar, isIncrementalSearchingEnabled) = (false, true, true, true)
        // What is typed is what is saved.
        (isAutomaticQuoteSubstitutionEnabled, isAutomaticDashSubstitutionEnabled, isAutomaticTextReplacementEnabled, isAutomaticSpellingCorrectionEnabled, isAutomaticLinkDetectionEnabled) = (false, false, false, false, false)
        isContinuousSpellCheckingEnabled = true
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.25
        font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        (defaultParagraphStyle, textColor, backgroundColor) = (paragraph, .textColor, .textBackgroundColor)
        typingAttributes = [.font: font!, .paragraphStyle: paragraph, .foregroundColor: NSColor.textColor]
        textContainerInset = NSSize(width: 14, height: 14)
        (isVerticallyResizable, autoresizingMask, minSize, maxSize) = (true, [.width], .zero, NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        delegate = self
        setAccessibilityLabel("Markdown")
        setAccessibilityIdentifier("markdown.source")
        string = model.text
    }
    override init(frame: NSRect, textContainer: NSTextContainer?) { fatalError("init(frame:textContainer:) has not been implemented") }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Takes over a text from outside. What was typed before cannot be undone in it: it was another text.
    func follow(adopted: Int, isLocked: Bool) {
        isEditable = !isLocked
        guard adopted != shown else { return }
        shown = adopted
        let place = selectedRange()
        string = model.text
        undoManager?.removeAllActions(withTarget: textStorage as Any)
        undoManager?.removeAllActions()
        setSelectedRange(NSRange(location: min(place.location, (string as NSString).length), length: 0))
    }
    func textDidChange(_ notification: Notification) { model.type(string) }
    override func insertNewline(_ sender: Any?) { if usesReturn { insertText("\r\n", replacementRange: selectedRange()) } else { super.insertNewline(sender) } }
}

private struct MarkdownSourceView: View {
    let model: MarkdownEditorModel, view: MarkdownTextView
    var body: some View { MarkdownSource(view: view, adopted: model.adopted, isLocked: model.isLocked) }
}
private struct MarkdownSource: NSViewRepresentable {
    let view: MarkdownTextView, adopted: Int, isLocked: Bool

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        (scroll.hasVerticalScroller, scroll.documentView, scroll.drawsBackground, scroll.findBarPosition) = (true, view, true, .aboveContent)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) { view.follow(adopted: adopted, isLocked: isLocked) }
}
