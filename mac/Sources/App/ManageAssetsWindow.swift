import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowMacViews
import ImageFlowUI
import SwiftUI

/// Manage Assets of one book: hosts `ManageAssetsView`, and passes what is chosen there on to the book's window, which has these commands for the strip.
@MainActor
final class ManageAssetsWindow: NSWindowController, NSWindowDelegate {
    let model = ManageAssetsModel()
    private unowned let book: BookWindowController
    /// As they were listed last, by their paths.
    private var unused: [String: UnusedFile] = [:]
    private var asked = 0
    private var isRunning = false
    /// Questions of the book's commands belong here now, and not to its own window.
    var asks: Bool { window.map { isRunning || $0.isKeyWindow || $0.attachedSheet != nil } ?? false }

    init(_ book: BookWindowController) {
        self.book = book
        let window = ListWindow([.titled, .closable, .miniaturizable, .resizable])
        super.init(window: window)
        (window.title, window.toolbarStyle) = ("Assets", .unified)
        fillWindow(with: ManageAssetsView(model: model), size: NSSize(width: 900, height: 560), minSize: NSSize(width: 640, height: 320), hasToolbar: true, savedAs: book.services.preferences.frameName("ManageAssetsWindow"), isListed: true)
        model.onCommand = { [weak self] in self?.run($0, $1) }
        model.onCancel = { [weak book] in book?.editing.copying?.cancel() }
        model.onTrash = { [weak self] in self?.trash($0) }
        model.onRevealUnused = { [weak book] path in
            Task {
                guard let folder = await book?.editing.session.current.snapshot.folder else { return }
                book?.assetOperations.reveal([folder.appendingPathComponent(path).path])
            }
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func showWindow(_ sender: Any?) {
        if let window, !window.isVisible { stepAside(window) }
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        follow()
    }
    /// The assets of the book and what is done with them, for as long as the window is there.
    private var followers: [Follower] = []
    private func follow() {
        end()
        followers = [Follower(of: { [weak book] in book?.assets }) { [weak self] in if let assets = $0 { self?.show(assets) } },
                     Follower(of: { [weak book] in (book?.acceptsEdits == true, book?.copying?.text, book?.editing.copying) }) { [weak self] in self?.show($0, progress: $1, isCopying: $2 != nil) }]
    }
    private func end() {
        for follower in followers { follower.end() }
        followers = []
    }
    func windowWillClose(_ notification: Notification) { end() }
    /// That of another book opens beside it, not exactly on it: all of them have one saved frame.
    private func stepAside(_ window: NSWindow) {
        let others = NSApp.windows.filter { $0 !== window && $0 is ListWindow && $0.isVisible }
        for _ in others {
            guard let other = others.first(where: { abs($0.frame.minX - window.frame.minX) < 8 && abs($0.frame.maxY - window.frame.maxY) < 8 }) else { return }
            window.cascadeTopLeft(from: other.cascadeTopLeft(from: .zero))
        }
    }
    /// The commands of the menu bar are those of its book.
    func windowDidBecomeKey(_ notification: Notification) {
        if !book.bookWindow.isMainWindow { book.bookWindow.makeMain() }
        lookForUnused()
    }

    private func show(_ assets: AssetState) {
        window?.subtitle = book.bookWindow.title
        model.show(assets.items)
        lookForUnused()
    }
    private func show(_ acceptsEdits: Bool, progress: String?, isCopying: Bool) {
        if model.progress != progress { model.progress = progress }
        let isEnabled = acceptsEdits && progress == nil && !isCopying
        if model.isEnabled != isEnabled { model.isEnabled = isEnabled }
    }
    /// What came of a command, which the status bar of the book's window says too.
    func note(_ words: String) {
        guard window?.isVisible == true else { return }
        model.notice = words
        clearing?.cancel()
        clearing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { self?.model.notice = nil }
        }
    }
    private var clearing: Task<Void, Never>?

    private func lookForUnused() {
        guard window?.isVisible == true else { return }
        let session = book.editing.session
        asked += 1
        let turn = asked
        Task { [weak self] in
            let files = await session.unusedFiles()
            guard let self, turn == asked else { return }
            unused = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
            model.show(unused: files.map { .init(id: $0.path, name: $0.name, size: $0.size) })
        }
    }
    private func trash(_ paths: [String]) {
        guard book.acceptsEdits else { return book.refuseUnsupported() }
        let editing = book.editing
        let files = paths.compactMap { unused[$0] }, move = book.services.trash
        book.begin { [weak self] in
            do {
                let removed = try await editing.session.remove(unused: files, trash: move), count = removed.files.count
                var words = count == 0 ? "No file was moved to the Trash." : "Moved \(count) file\(count == 1 ? "" : "s") to the Trash."
                if let first = removed.kept.first { words += " \(removed.kept.count) stayed: “\(first.file.name)”: \(first.reason)" }
                self?.book.report(words)
            } catch { self?.book.alertSheet("The files could not be moved to the Trash", detail: error.localizedDescription) }
            self?.lookForUnused()
        }
    }
    private func run(_ command: AssetCommand, _ items: [AssetItem]) {
        isRunning = true
        defer { isRunning = false }
        book.assetOperations.run(command, items)
        if case .goTo = command { book.bookWindow.makeKeyAndOrderFront(nil) }
    }
}

/// The book's window stays the main one, with its menu bar and its Undo.
private final class ListWindow: NSWindow {
    override var canBecomeMain: Bool { false }
}
