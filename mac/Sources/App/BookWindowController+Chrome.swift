import AppKit
import ImageFlowBook
import ImageFlowMacViews
import ImageFlowUI

/// The window chrome's commands that belong to no one panel: Focus Mode, and the File menu's export items.
extension BookWindowController {
    /// Every panel is hidden.
    private var panelsAllHidden: Bool { sidebar.mode == .hidden && assetsMode == .hidden && inspector.mode == .hidden }

    /// Focus Mode has the panels as they are now, and not the user: their modes are not to be remembered. Of this window alone.
    var remembersPanels: Bool { focusRestore == nil }

    /// Focus Mode is on: it hid the panels, and none has come back.
    var isFocusMode: Bool { focusRestore != nil && panelsAllHidden }

    /// A panel brought back by hand ends Focus Mode: the layout in force is the one to remember from then on.
    /// Called from the chrome refresh; a toggle in progress (which hides the panels one by one) is left alone.
    func endFocusIfBroken() {
        guard focusRestore != nil, !focusTransition, !panelsAllHidden else { return }
        focusRestore = nil
        PanelPreferences.save("sidebar", mode: sidebar.mode, persists: remembersPanels)
        PanelPreferences.save("assets", mode: assetsMode, persists: remembersPanels)
        PanelPreferences.save("inspector", mode: inspector.mode, persists: remembersPanels)
    }

    /// Hides the sidebar, the assets and the inspector, or brings them back in the modes they had.
    @objc func toggleFocusMode() {
        focusTransition = true
        defer { focusTransition = false; refreshChrome() }
        if isFocusMode, let saved = focusRestore {
            focusRestore = nil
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
            sidebar.setMode(.hidden)
            setAssetsMode(.hidden)
            inspector.setMode(.hidden)
        }
    }

    @objc func exportContentPDF() { jobs.export(cover: false) }
    @objc func exportCoverPDF() { jobs.export(cover: true) }
    @objc func exportProofPDF() { jobs.exportProof() }
}

extension BookWindowController {
    /// Undo and Redo in the toolbar may be about something else now (`UndoRouting`).
    func historyChanged() { sidebar?.split.historyChanged() }

    /// Where the book of this window is.
    var folderOfDocument: URL? { (document as? NSDocument)?.fileURL }

    /// Something of what the Electron app had for this book, which it knows by its folder.
    func shownByElectron<Value>(_ read: (ElectronViews, String) -> Value?) -> Value? {
        guard let views = PanelPreferences.electron, let folder = folderOfDocument, let name = ElectronBook.viewKey(of: folder) else { return nil }
        return read(views, name)
    }
}
