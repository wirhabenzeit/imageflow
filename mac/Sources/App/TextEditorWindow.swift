import AppKit
import CoreServices
import ImageFlowConcurrency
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
    /// Texts that are being copied into the book: nothing is typed into their originals until it has the copies.
    private var held: Set<String> = []

    init(_ book: BookWindowController) { self.book = book }

    /// Edit Text…: brings the window of the text to the front, or opens one. `isAllowed`: the user has just made or chosen the text.
    func edit(_ id: String) {
        if let window = windows[id] { return window.showWindow(nil) }
        guard let book, opening.insert(id).inserted else { return }
        let editing = book.editing
        Task { [weak self] in
            do {
                // What is being typed for it on the page is to be in the text.
                if let problem = await book.settlePage() { throw BookEditing.SourceFailure(errorDescription: problem) }
                let text = BookText(id, in: editing)
                if try await self?.mayOpen(text, editing) == true {
                    let (place, contents) = (try await text.place(), try await text.read())
                    if let self, !book.editorBridge.coordinator.isClosing { show(text, place, contents) }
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
        let answer = await withCheckedContinuation { continuation in alert.beginSheetModal(for: book.bookWindow) { continuation.resume(returning: $0) } }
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
        window.window?.cascadeTopLeft(from: book.map { NSPoint(x: $0.bookWindow.frame.minX + 60 + CGFloat(windows.count % 6) * 24, y: $0.bookWindow.frame.maxY - 60 - CGFloat(windows.count % 6) * 24) } ?? .zero)
        windows[text.id] = window
        if held.contains(text.id) { model.hold(.copying) }
        window.showWindow(nil)
    }

    /// The book changed: a text may have changed, or have another name.
    func refresh() { for window in windows.values { window.look() } }
    /// Saves what is typed in them, as far as that goes now: with the book.
    func save() async { for window in windows.values { _ = await window.model.settle() } }
    /// Saves these texts (nil: all) before something that needs them saved, and throws if one is not. `holds`: nothing more is typed in them until `release`.
    func settle(_ ids: Set<String>?, holds: Bool) async throws {
        let some = windows.filter { ids?.contains($0.key) != false }.values
        if holds {
            held = ids ?? Set(windows.keys)
            for window in some { window.model.hold(.copying) }
        }
        for window in some {
            guard await window.model.settle() else { throw BookEditing.SourceFailure(errorDescription: "“\(window.model.name)” is not saved. Go back to its window, or close it, and try again.") }
        }
    }
    func release() {
        held = []
        for window in windows.values { window.model.release(.copying) }
    }
    /// Before the book closes. False if something typed is not saved: that window is then in front, and says why. Nothing more is typed in any of them from now on, not while the user is asked about
    /// one of them either: until they are gone, or `unlock`.
    func settle() async -> Bool {
        for window in windows.values { window.model.hold(.closing) }
        for window in windows.values {
            guard await window.mayClose() else {
                unlock()
                return false
            }
        }
        return true
    }
    func unlock() { for window in windows.values { window.model.release(.closing) } }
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
    /// Watches the parent folder of an external linked file so outside edits show without polling.
    private var fileWatch: LinkedFileWatcher?
    /// Looks every few seconds where the file is on a volume of another computer: FSEvents tells nothing of what is changed there.
    private var slowLook: Timer?
    private var isAsking = false, isDone = false

    init(_ model: MarkdownEditorModel, _ text: BookText, of book: BookWindowController?) {
        (self.model, self.text, self.book) = (model, text, book)
        let window = EditorPanelWindow([.titled, .closable, .miniaturizable, .resizable])
        textView = MarkdownTextView(model)
        super.init(window: window)
        window.toolbarStyle = .unifiedCompact
        fillWindow(with: MarkdownEditorView(model: model) { [textView] in MarkdownSource(view: textView) }, size: NSSize(width: 1060, height: 720), minSize: NSSize(width: 680, height: 420), hasToolbar: true, isListed: true)
        model.onChange = { [weak self] in self?.showState() }
        model.onFollow = { [weak textView] in textView?.follow() }
        showState()
        updateFileWatch()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func updateFileWatch() {
        let folder = model.linkedPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
        guard folder != fileWatch?.folder else { return }
        stopWatching()
        guard let folder else { return }
        fileWatch = LinkedFileWatcher(folder: folder) { [weak self] in Task { @MainActor in self?.look() } }
        Task { [weak self] in
            // Not on the main thread, which would wait for a server that does not answer. A folder that cannot be asked may be on a volume that is away.
            let isLocal = await offMain { (try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal ?? false }
            guard let self, !isLocal, !isDone, fileWatch?.folder == folder, slowLook == nil else { return }
            slowLook = .scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        }
    }
    private func stopWatching() {
        fileWatch?.stop()
        fileWatch = nil
        slowLook?.invalidate()
        slowLook = nil
    }

    /// The menus act on the book of the text as they do in the book's own window: export, assets, panels, zoom, and what the document itself does.
    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if let book {
            if book.responds(to: action) { return book }
            if let part = book.supplementalTarget(forAction: action, sender: sender) { return part }
            if let document = book.document as? NSDocument, document.responds(to: action) { return document }
        }
        return super.supplementalTarget(forAction: action, sender: sender)
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        window?.makeFirstResponder(textView)
    }
    private func showState() {
        guard let window else { return }
        window.title = model.name
        window.subtitle = book?.bookWindow.title ?? ""
        window.isDocumentEdited = model.isEdited
    }
    /// Whether the text is another one outside, or has another name.
    func look() {
        guard !isDone else { return }
        // What changes during a look may be too late for it, and nothing tells of it again.
        guard !isLooking else { return looksAgain = true }
        isLooking = true
        Task {
            defer { isLooking = false }
            repeat {
                looksAgain = false
                if let place = try? await text.place(), !isDone {
                    if model.name != place.name { model.name = place.name }
                    if model.linkedPath != place.linkedPath {
                        model.linkedPath = place.linkedPath
                        updateFileWatch()
                    }
                    if model.dialect != place.dialect { model.dialect = place.dialect }
                }
                // It may be closed by now, and its book too.
                if !isDone { await model.refresh() }
            } while looksAgain && !isDone
        }
    }
    private var isLooking = false, looksAgain = false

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
        stopWatching()
        model.end()
        if let window { for sheet in window.sheets { window.endSheet(sheet) } }
        close()
        onClose?()
    }
    func windowDidBecomeKey(_ notification: Notification) { look() }
}

/// The text editor window: its Undo/Redo acts on the text view's undo manager via the responder chain.
private final class EditorPanelWindow: NSWindow {
    @objc func undoBook(_ sender: Any?) { undoManager?.undo() }
    @objc func redoBook(_ sender: Any?) { undoManager?.redo() }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool { offers(item) ?? super.validateMenuItem(item) }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool { offers(item) ?? super.validateUserInterfaceItem(item) }
    private func offers(_ item: NSValidatedUserInterfaceItem) -> Bool? {
        let isUndo = item.action == #selector(undoBook(_:))
        guard isUndo || item.action == #selector(redoBook(_:)) else { return nil }
        if (firstResponder as? NSTextView)?.isEditable == false { return false }
        (item as? NSMenuItem)?.title = isUndo ? undoManager?.undoMenuItemTitle ?? "Undo" : undoManager?.redoMenuItemTitle ?? "Redo"
        return (isUndo ? undoManager?.canUndo : undoManager?.canRedo) ?? false
    }
}

/// The text itself: the system's text view, for its find bar, spelling and Undo, which SwiftUI's `TextEditor` does not offer (no find bar before a scene's, and no way to keep the line ends of a file).
final class MarkdownTextView: NSTextView, NSTextViewDelegate {
    private let model: MarkdownEditorModel
    private var isFollowing = false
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

    /// Shows the model's text if it is one from outside, and takes keys or not. The model calls it at once, so that no key comes in between and saves the old text over the new one.
    /// The change is a step of Undo: what was typed before can be brought back.
    func follow() {
        isFollowing = true
        defer { isFollowing = false }
        isEditable = true
        if hasMarkedText() { unmarkText() }
        if !string.utf8.elementsEqual(model.text.utf8) {
            let place = selectedRange(), whole = NSRange(location: 0, length: (string as NSString).length)
            breakUndoCoalescing()
            if shouldChangeText(in: whole, replacementString: model.text) {
                textStorage?.replaceCharacters(in: whole, with: NSAttributedString(string: model.text, attributes: typingAttributes))
                didChangeText()
            }
            endUndoStep()
            setSelectedRange(NSRange(location: min(place.location, (string as NSString).length), length: 0))
        }
        isEditable = !model.isLocked
    }
    /// A step of Undo ends with the next event, and there may be none for long while the user is in another app: the next change would be part of it.
    func endUndoStep() {
        breakUndoCoalescing()
        guard let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) else { return }
        NSApp.postEvent(event, atStart: false)
    }
    func textDidChange(_ notification: Notification) { if !isFollowing { model.type(string) } }
    override func insertNewline(_ sender: Any?) { if usesReturn { insertText("\r\n", replacementRange: selectedRange()) } else { super.insertNewline(sender) } }
}

private struct MarkdownSource: NSViewRepresentable {
    let view: MarkdownTextView

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        (scroll.hasVerticalScroller, scroll.documentView, scroll.drawsBackground, scroll.findBarPosition) = (true, view, true, .aboveContent)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}

/// Watches the parent folder of an external linked text via FSEvents instead of polling on a timer.
private final class LinkedFileWatcher {
    let folder: String
    /// Runs on `queue`. The pointer it travels in hides that from the compiler, so its type has to say it: a block of the main actor would stop the app there.
    private final class Callback: Sendable { let run: @Sendable () -> Void; init(_ run: @escaping @Sendable () -> Void) { self.run = run } }
    private let queue = DispatchQueue(label: "ch.wirhabenzeit.imageflow.text-editor-watch", qos: .utility)
    private var stream: FSEventStreamRef?

    init(folder: String, onChange: @escaping @Sendable () -> Void) {
        self.folder = folder
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(Callback(onChange)).toOpaque(),
            retain: nil,
            release: { Unmanaged<Callback>.fromOpaque($0!).release() },
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
        stream = FSEventStreamCreate(
            nil,
            { _, info, _, _, _, _ in Unmanaged<Callback>.fromOpaque(info!).takeUnretainedValue().run() },
            &context,
            [folder] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.2,
            flags
        )
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    func stop() {
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    deinit { stop() }
}
