import AppKit
import ImageFlowBook
import ImageFlowBookCore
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
        let window = ListWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init(window: window)
        (window.isReleasedWhenClosed, window.isRestorable, window.minSize, window.delegate) = (false, false, NSSize(width: 640, height: 320), self)
        (window.title, window.toolbarStyle) = ("Assets", .unified)
        let host = NSHostingController(rootView: ManageAssetsView(model: model))
        host.sizingOptions = []
        host.sceneBridgingOptions = [.toolbars]
        window.contentViewController = host
        window.setContentSize(NSSize(width: 900, height: 560))
        QuietChecks.keepBack(window)
        window.center()
        if !BookJobs.automated { windowFrameAutosaveName = "ManageAssetsWindow" }
        model.onCommand = { [weak self] in self?.run($0, $1) }
        model.onCancel = { [weak book] in book?.editing.copying?.cancel() }
        model.onTrash = { [weak self] in self?.trash($0) }
        model.onRevealUnused = { [weak book] path in
            Task {
                guard let folder = await book?.editing.session.current.snapshot.folder else { return }
                Self.reveal([folder.appendingPathComponent(path).path], book)
            }
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func showWindow(_ sender: Any?) {
        if let window, !window.isVisible { stepAside(window) }
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        refresh()
    }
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

    /// The book, its assets or what is done with them changed.
    func refresh() {
        guard let window, window.isVisible, let assets = book.assets else { return }
        window.subtitle = book.bookWindow.title
        model.show(assets.items)
        model.isEnabled = book.acceptsEdits && book.editing.copying == nil
        lookForUnused()
    }
    func show(progress: String?) {
        if model.progress != progress { model.progress = progress }
        let isEnabled = book.acceptsEdits && progress == nil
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
        let files = paths.compactMap { unused[$0] }, move = Self.trash
        editing.begin { [weak self] in
            do {
                let removed = try await editing.session.remove(unused: files, trash: move), count = removed.files.count
                var words = count == 0 ? "No file was moved to the Trash." : "Moved \(count) file\(count == 1 ? "" : "s") to the Trash."
                if let first = removed.kept.first { words += " \(removed.kept.count) stayed: “\(first.file.name)”: \(first.reason)" }
                self?.book.report(words)
            } catch { self?.book.alertSheet("The files could not be moved to the Trash", detail: error.localizedDescription) }
            self?.lookForUnused()
        }
    }
    /// A check has a folder for it, and never the user's Trash.
    private nonisolated static let trash: @Sendable (URL) throws -> Void = { file in
        guard CheckMode.isOn else { return try FileManager.default.trashItem(at: file, resultingItemURL: nil) }
        guard let bin = CheckMode.environment["IMAGEFLOW_TEST_TRASH"] else { throw CocoaError(.featureUnsupported) }
        try FileManager.default.moveItem(at: file, to: URL(fileURLWithPath: bin).appendingPathComponent(file.lastPathComponent))
    }
    private static func reveal(_ paths: [String], _ book: BookWindowController?) {
        if BookJobs.automated { book?.filesOpened.append("reveal " + paths.map { ($0 as NSString).lastPathComponent }.joined(separator: " ")) } else {
            NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
        }
    }

    private func run(_ command: ManageAssetsModel.Command, _ items: [AssetItem]) {
        let ids = items.map(\.source)
        isRunning = true
        defer { isRunning = false }
        switch command {
        // The view does that.
        case .quickLook: break
        case .edit: if let first = ids.first { book.editText(first) }
        case .open: if let text = book.assets?.texts.first(where: { $0.id == ids.first }), let problem = book.openText(text) { book.alertSheet(problem, detail: nil) }
        case .reveal: Self.reveal(items.compactMap(\.path), book)
        case .rename: if let item = items.first { book.renameAsset(kind: item.kind, id: item.source, currentName: item.fileName) }
        case .copy: book.copyIntoBook(items.map(\.id))
        case .remove: book.removeAssets(items)
        case .showInLightroom: book.showInLightroom(photoIDs: ids)
        case .refresh: book.refreshFromLightroom(ids)
        case .showInPhotos: book.showInPhotos(ids)
        case .launchLightroom: book.launchLightroomClassic()
        case .allowPhotos: book.allowPhotosAccess()
        case .locate: if let item = items.first { book.locateAsset(kind: item.kind, id: item.source) }
        case .locateFolder: book.locateMissingAssets()
        case .importFiles: book.runImportPanel()
        case .goTo(let sheet):
            book.goToSheet(sheet)
            book.bookWindow.makeKeyAndOrderFront(nil)
        }
    }
}

/// The book's window stays the main one, with its menu bar and its Undo.
private final class ListWindow: NSWindow {
    override var canBecomeMain: Bool { false }
}
