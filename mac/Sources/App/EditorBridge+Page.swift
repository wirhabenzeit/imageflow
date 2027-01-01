import AppKit
import ImageFlowBookCore
import ImageFlowLiveEditor
import ImageFlowMacViews
import ImageFlowPageChannel
import ImageFlowUI
import UniformTypeIdentifiers

/// What the window makes of what the live page tells of and asks for (`LivePage`).
extension EditorBridge: LivePageHost {
    func page(_ page: LivePage, hasTold news: LivePage.News) {
        guard page === livePage else { return }
        switch news {
        case .bar: applyEditBar()
        case .editing:
            applyEditBar()
            host.editorWorkStateDidChange()
        case .edits, .typing: host.editorWorkStateDidChange()
        case .edited: showEditedBox()
        case .selection: page.selection.map(take)
        case .carrying: carrying(page.carrying)
        // Unlike a key that is held back, what is typed is meant for the open text: the sheet is there at once, and nothing of it is lost.
        case .input: if page.isTyping { host.editorRevealSelection(animated: false) }
        case .recovered: editBar.settings.recovered = page.recovered
        case .places, .shown: break
        }
    }

    func page(_ page: LivePage, hasEndedWith edits: LivePage.Edits) {
        guard page === livePage else { return }
        // What of its edits the app was asked for goes on. Whether that is all of them only the page knew.
        if edits.arePending, !coordinator.isClosing {
            host.showNotice("The editor ended before the book confirmed your last change\(edits.unconfirmed.map { " “\($0)”" } ?? ""). Look at the sheet: the change may be missing.", isError: true)
        }
        pageMenu.close()
        hideEditBar()
        carrying(nil)
        host.editorWorkStateDidChange()
    }

    // MARK: What the page asks for

    func page(_ page: LivePage, asksFor menu: AppAsksContextMenu) {
        guard page === livePage, !coordinator.isClosing else { return }
        // The pointer may go on while the menu is made.
        host.showMenu(menu, at: NSEvent.mouseLocation)
    }
    func page(_ page: LivePage, pressed key: AppAsksCanvasKey) -> Bool {
        guard page === livePage, !coordinator.isClosing else { return false }
        return host.takeCanvasKey(key)
    }
    func page(_ page: LivePage, asksFor caption: AppAsksEditCaption) -> Bool {
        guard page === livePage, acceptsEdits else { return false }
        host.caption.open(BoxPlace(ExactString(caption.box), of: ExactString(caption.spread), page: caption.page.flatMap(PageSide.init)))
        return true
    }
    func page(_ page: LivePage, asksFor files: AppAsksChooseFiles) -> Bool { page === livePage && chooseFiles(files) }
    func page(_ page: LivePage, hasGuides info: AppAsksCanvasInfo) { host.takeCanvasInfo(info) }
    func page(_ page: LivePage, says notice: AppAsksShowNotice) { host.showNotice(notice.text, isError: notice.isError) }
    func page(_ page: LivePage, asksFor action: AppAsksSourceAction) -> String? { host.performSourceAction(action) }

    /// The user chooses a file from the disk for a box: one step of Undo brings it into the book and the box.
    @discardableResult
    func chooseFiles(_ ask: AppAsksChooseFiles) -> Bool {
        guard acceptsEdits, workspace.index(of: ask.spread) != nil else { return false }
        // Automated tests intercept this through `filesAsked`.
        if BookJobs.automated { filesAsked = ask; return true }
        let isPhoto = ask.kind == "photo", panel = NSOpenPanel()
        panel.title = isPhoto ? "Choose Photo" : "Choose Markdown File"
        panel.prompt = "Choose"
        panel.canChooseDirectories = false
        panel.resolvesAliases = true
        panel.allowedContentTypes = isPhoto ? [.image] : UTType(filenameExtension: "md").map { [$0] } ?? []
        panel.beginSheetModal(for: bookWindow) { [weak self] response in
            guard response == .OK, let path = panel.url?.path else { return }
            self?.host.importFile(path, for: ask)
        }
        return true
    }

    // MARK: Edits without an answer

    /// The page could not finish, so the book was not closed or saved, or the sheet stays. A refused edit is the user's to correct on the page. But an edit that the book does not
    /// confirm, or a page that does not answer, would hold up every attempt: the user can go on without it.
    func page(_ page: LivePage, couldNotFinish failure: PageFailure) {
        guard page === livePage, !isAskingToDiscard, page.isStuck(after: failure) else { return }
        isAskingToDiscard = true
        let alert = NSAlert(), change = page.edits.unconfirmed.map { "the change “\($0)”" }
        alert.messageText = change.map { "ImageFlow could not confirm \($0)." } ?? "The editor does not answer."
        alert.informativeText = change == nil
            ? "What you did last on this sheet may not be in the book. You can try again, or discard it and go on with the book as it is."
            : "The book may have it or not. You can try again, or discard it and go on with the book as it is. If the book has the change by then, it stays."
        for title in ["Try Again", "Discard", "Cancel"] { alert.addButton(withTitle: title) }
        alert.buttons[1].hasDestructiveAction = true
        Task { [weak self, bookWindow] in
            let answer = await AppPorts.answer(to: alert, on: bookWindow)
            guard let self else { return }
            isAskingToDiscard = false
            switch answer {
            case .alertFirstButtonReturn: livePage?.finish(within: LivePage.patience.work) { _ in }
            case .alertSecondButtonReturn: discardEdits()
            default: break
            }
        }
    }

    /// The user goes on without what the page cannot finish. A page that does not even answer this is replaced by another one; what was typed in it is offered there
    /// from its backup.
    func discardEdits() {
        guard let page = livePage, page.channel.isConnected else { return }
        Task { [weak self] in
            let isDiscarded = await page.discard()
            guard let self, livePage === page, !coordinator.isClosing, !isDiscarded else { return }
            dropEditor()
            if let active { openFailed(active, "The editor did not answer and was opened anew.") }
            selectAgain()
        }
    }
}

/// What the previews have to know of the live sheet.
extension EditorBridge: LiveSheet {
    var isClosing: Bool { coordinator.isClosing }
    var isBusy: Bool { pending != nil }
    var hasEditBar: Bool { editBarState.kind != .none }
    func placeLiveSheet() { placeBrowser() }
}
