import AppKit
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowPictures
import ImageFlowUI

/// What the window does with assets that the book has: Copy into Book, and showing them in the library or program they are from.
extension BookWindowController {
    static func key(_ kind: AssetKind, _ id: String) -> String {
        switch kind {
        case .photo: "photo:" + id
        case .text: "markdown:" + id
        case .file: "file:" + id
        }
    }

    // MARK: Copy into Book

    /// The assets with these keys (nil: all) as the question before Copy into Book needs them.
    func question(of keys: Set<String>?) -> CopyQuestion {
        guard let assets else { return CopyQuestion([]) }
        func isThere(_ state: String?) -> Bool { state == nil || state == "available" }
        let all = assets.photos.map { CopyQuestion.Asset(key: Self.key(.photo, $0.id), name: $0.title, provider: $0.provider, isAvailable: isThere($0.sourceState)) }
            + assets.texts.map { CopyQuestion.Asset(key: Self.key(.text, $0.id), name: $0.fileName, provider: $0.provider, isAvailable: isThere($0.sourceState)) }
            + assets.fileList.map { CopyQuestion.Asset(key: Self.key(.file, $0.id), name: $0.fileName, provider: $0.provider, isAvailable: isThere($0.sourceState)) }
        return CopyQuestion(all.filter { keys?.contains($0.key) != false })
    }
    /// Copy into Book… of these assets, or Copy All into Book…, asked in the window that the command came from.
    func copyIntoBook(_ keys: [String]?) {
        guard acceptsEdits else { return refuseUnsupported() }
        let question = question(of: keys.map(Set.init))
        guard !question.keys.isEmpty else { return report("All assets are in the book already.") }
        // What cannot be copied is not asked about. The window may be another one after a wait.
        let window = askingWindow
        Task {
            let away = await editing.unreachable(of: question.keys)
            guard !away.isEmpty else { return confirmCopy(question, on: window) }
            let gone = Set(away.map(\.key)), others = question.keys.filter { !gone.contains($0) }
            switch await UnreachableCopiesSheet.ask(UnreachableCopies(away.map { .init(name: $0.name, place: $0.place.shown) }, others: others.count), on: window) {
            case .locateFolder: askForFolder(on: window)
            case .copyOthers: confirmCopy(self.question(of: Set(others)), on: window)
            case .cancel: break
            }
        }
    }
    private func confirmCopy(_ question: CopyQuestion, on window: NSWindow) {
        let run = { [weak self] in
            guard let self else { return }
            report("Copying into the book…")
            changeSources { editing in
                try await editing.copyIntoBook(question.keys) ?? "Copying was cancelled. The book was not changed."
            }
        }
        guard let words = question.words else { return report("All assets are in the book already.") }
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (words.message, words.detail)
        alert.addButton(withTitle: "Copy into Book")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { run() } }
    }
    @objc func copyChosenIntoBook() { copyIntoBook(assetStrip.selectedIDs.map { Self.key(assetStrip.model.activeTab, $0) }) }
    @objc func copyAllIntoBook() { copyIntoBook(nil) }
    var canCopyChosen: Bool { !question(of: Set(assetStrip.selectedIDs.map { Self.key(assetStrip.model.activeTab, $0) })).keys.isEmpty }

    // MARK: Texts

    /// Edit Text…: in a window of its own.
    func edit(_ text: TextAsset) {
        editText(text.id)
    }
    func editText(_ id: String) {
        guard acceptsEdits else { return refuseUnsupported() }
        textEditors.edit(id)
    }
    /// The program that the folder of a linked text belongs to, and what opens the text there.
    func program(of text: TextAsset) -> (name: String, open: () -> Void)? {
        guard text.provider == "linked", let path = text.originalPath, let address = Obsidian.address(of: path) else { return nil }
        return ("Obsidian", { [weak self] in self?.openInObsidian(address) })
    }
    private func openInObsidian(_ address: URL) {
        if BookJobs.automated { return filesOpened.append(address.absoluteString) }
        if !NSWorkspace.shared.open(address) { alertSheet("Obsidian could not be opened", detail: "Is it installed?") }
    }
    /// Opens a text's file in its own program.
    func openText(_ text: TextAsset) -> String? {
        if let program = program(of: text) {
            program.open()
            return nil
        }
        guard let path = text.originalPath, FileManager.default.fileExists(atPath: path) else { return "The text’s file is missing." }
        if BookJobs.automated { filesOpened.append("open " + (path as NSString).lastPathComponent) } else if !NSWorkspace.shared.open(URL(fileURLWithPath: path)) { return "No app could open " + (path as NSString).lastPathComponent + "." }
        return nil
    }

    // MARK: Elsewhere

    /// Show in Photos: its app shows one photo at a time.
    func showInPhotos(_ ids: [String]) {
        Task { [weak self, editing] in
            do {
                let (url, words) = try await editing.photosAddress(of: ids)
                if BookJobs.automated { self?.filesOpened.append(url.absoluteString) } else { NSWorkspace.shared.open(url) }
                if let words { self?.report(words) }
            } catch { self?.alertSheet(error.localizedDescription, detail: nil) }
        }
    }
}

extension UnreachableOriginal.Place {
    fileprivate var shown: UnreachableCopies.Place {
        switch self {
        case .lightroom: .library("Lightroom Classic")
        case .photos: .library("Photos")
        case .folder(let path): .folder((path as NSString).abbreviatingWithTildeInPath)
        }
    }
}
