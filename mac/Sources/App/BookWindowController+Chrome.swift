import AppKit
import ImageFlowBook
import ImageFlowUI

/// The window chrome's commands that belong to no one panel: Focus Mode, and the File menu's export items.
extension BookWindowController {
    /// Every panel is hidden.
    private var panelsAllHidden: Bool { sidebar.mode == .hidden && assetsMode == .hidden && inspector.mode == .hidden }

    /// Focus Mode is on: it hid the panels, and none has come back.
    var isFocusMode: Bool { focusRestore != nil && panelsAllHidden }

    /// A panel brought back by hand ends Focus Mode: the layout in force is the one to remember from then on.
    /// Called from the chrome refresh; a toggle in progress (which hides the panels one by one) is left alone.
    func endFocusIfBroken() {
        guard focusRestore != nil, !focusTransition, !panelsAllHidden else { return }
        focusRestore = nil
        PanelPreferences.suspended = false
        PanelPreferences.save("sidebar", mode: sidebar.mode)
        PanelPreferences.save("assets", mode: assetsMode)
        PanelPreferences.save("inspector", mode: inspector.mode)
    }

    /// Hides the sidebar, the assets and the inspector, or brings them back in the modes they had.
    @objc func toggleFocusMode() {
        focusTransition = true
        defer { focusTransition = false; refreshChrome() }
        if isFocusMode, let saved = focusRestore {
            focusRestore = nil
            PanelPreferences.suspended = false
            sidebar.setMode(saved.sidebar)
            setAssetsMode(saved.assets)
            inspector.setMode(saved.inspector)
        } else if panelsAllHidden {
            // Nothing to hide: show the panels in their last visible modes instead.
            focusRestore = nil
            sidebar.toggle()
            toggleAssetStrip()
            inspector.toggle()
        } else {
            focusRestore = (sidebar.mode, assetsMode, inspector.mode)
            PanelPreferences.suspended = true
            sidebar.setMode(.hidden)
            setAssetsMode(.hidden)
            inspector.setMode(.hidden)
        }
    }

    /// The File menu, between the app menu and Edit: Export PDF… (⌘E) and, for a book with a cover, the cover.
    func installFileMenu(menu: NSMenu) {
        let file = NSMenu(title: "File")
        let content = file.addItem(withTitle: "Export PDF…", action: #selector(exportContentPDF), keyEquivalent: "e")
        content.keyEquivalentModifierMask = [.command]
        content.target = self
        let cover = file.addItem(withTitle: "Export Cover PDF…", action: #selector(exportCoverPDF), keyEquivalent: "")
        cover.target = self
        let proof = file.addItem(withTitle: "Export Proof…", action: #selector(exportProofPDF), keyEquivalent: "e")
        proof.keyEquivalentModifierMask = [.command, .option]
        proof.target = self
        let item = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        item.submenu = file
        menu.insertItem(item, at: menu.items.firstIndex { $0.submenu?.title == "Edit" } ?? 0)
    }

    @objc func exportContentPDF() { jobs.export(cover: false) }
    @objc func exportCoverPDF() { jobs.export(cover: true) }
    @objc func exportProofPDF() { jobs.exportProof() }
}

extension BookWindowController {
    /// Where the book of this window is.
    var folderOfDocument: URL? { (window.windowController?.document as? NSDocument)?.fileURL }

    /// Something of what the Electron app had for this book, which it knows by its folder.
    func shownByElectron<Value>(_ read: (ElectronViews, String) -> Value?) -> Value? {
        guard let views = PanelPreferences.electron, let folder = folderOfDocument, let name = ElectronBook.viewKey(of: folder) else { return nil }
        return read(views, name)
    }
}
