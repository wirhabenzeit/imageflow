import AppKit
import ImageFlowBook
import ImageFlowMacViews
import ImageFlowUI

/// The window chrome's commands that belong to no one panel: Focus Mode, and the File menu's export items.
extension BookWindowController {
    // MARK: The layout of the window

    /// The panels and the canvas as this layout has them, in a window that opens. That is no choice of the user's, so it is not kept for the next one.
    func show(_ layout: BookWindowLayout) {
        isShowingLayout = true
        defer { isShowingLayout = false }
        workspace.leaveFocus()
        sidebar.show(layout.modes.sidebar, width: layout.sidebarWidth)
        inspector.show(layout.modes.inspector, width: layout.inspectorWidth)
        setAssetsMode(layout.modes.assets)
        canvasShows.show(layout.canvas)
    }

    /// The user has arranged the window: the next one opens so, and this one if macOS opens it again.
    func layoutChanged() {
        guard !isShowingLayout, !focusTransition else { return }
        PanelPreferences.layout = workspace.layout
        bookWindow.invalidateRestorableState()
    }

    /// A panel brought back by hand ends Focus Mode: the layout in force is the one to remember from then on.
    /// Called from the chrome refresh; a toggle in progress (which hides the panels one by one) is left alone.
    func endFocusIfBroken() {
        guard workspace.modesBeforeFocus != nil, !focusTransition, !workspace.hidesAllPanels else { return }
        workspace.leaveFocus()
        layoutChanged()
    }

    /// Hides the sidebar, the assets and the inspector, or brings them back in the modes they had.
    @objc func toggleFocusMode() {
        focusTransition = true
        defer {
            focusTransition = false
            layoutChanged()
            refreshChrome()
        }
        if workspace.isFocusMode, let modes = workspace.leaveFocus() {
            sidebar.setMode(modes.sidebar)
            setAssetsMode(modes.assets)
            inspector.setMode(modes.inspector)
        } else if workspace.hidesAllPanels {
            // Nothing to hide: show the panels in their last visible modes instead.
            sidebar.toggle()
            toggleAssetStrip()
            inspector.toggle()
        } else {
            workspace.enterFocus()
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
}
