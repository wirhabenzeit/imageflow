import AppKit
import ImageFlowMacViews
import ImageFlowPictures
import ImageFlowUI

/// What the menus, the panels and the checks ask of `AssetOperationsController`, and what the window does with the book's texts.
extension BookWindowController {
    static func key(_ kind: AssetKind, _ id: String) -> String { AssetOperationsController.key(kind, id) }

    // MARK: Import, remove, rename

    @objc func runImportPanel() { assetOperations.runImportPanel() }
    func importFiles(paths: [String], mode: String) { assetOperations.importFiles(paths: paths, mode: mode) }
    func removeAssets(kind: AssetKind, ids: [String]) { assetOperations.removeAssets(kind: kind, ids: ids) }
    func removeAssets(_ items: [AssetItem]) { assetOperations.removeAssets(items) }
    func renameAsset(kind: AssetKind, id: String, currentName: String) { assetOperations.renameAsset(kind: kind, id: id, currentName: currentName) }
    func createText() { assetOperations.createText() }

    // MARK: Originals that were moved

    @objc func retrySources() { assetOperations.retrySources() }
    @objc func locateMissingAssets() { assetOperations.locateMissingAssets() }
    @objc func locateChosenAsset() { assetOperations.locateChosenAsset() }
    func locateAsset(kind: AssetKind, id: String) { assetOperations.locateAsset(kind: kind, id: id) }

    // MARK: Copy into Book

    func copyIntoBook(_ keys: [String]?) { assetOperations.copyIntoBook(keys) }
    @objc func copyChosenIntoBook() { assetOperations.copyChosenIntoBook() }
    @objc func copyAllIntoBook() { assetOperations.copyIntoBook(nil) }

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
}
