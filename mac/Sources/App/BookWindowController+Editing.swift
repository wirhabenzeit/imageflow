import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing

/// A window whose book the app edits itself (`BookEditing`). An edit does not take the live sheet out of the editor, as one of the document service does:
/// the page shows what changed where it is, and the panels follow a moment later.
extension BookWindowController {
    func connectEditing() {
        guard let editing else { return }
        editing.settlePage = { [weak self] in await self?.settlePage() == nil }
        editing.onRefusal = { [weak self] message in
            self?.report(message)
            NSSound.beep()
        }
        editing.onChange = { [weak self] number, sheets in self?.sheetsChange(number, sheets) }
        editing.panels.onBook = { [weak self] in self?.show($0) }
        editing.follower.onMoved = { [weak self] in Task { await self?.bookMoved() } }
        editing.follower.onProblem = { [weak self] message in
            guard let self, !self.coordinator.isClosing else { return }
            self.report(message)
            NSSound.beep()
        }
    }

    /// A new service opens the book where it is now, and the window goes on with that one as after a crash, but without a word about it.
    private func bookMoved() async {
        _ = await settlePage(always: true)
        guard !coordinator.isClosing, supervisor.replace() else { return }
        isFollowingMove = true
        serviceEnded(message: "The book is at another place.")
    }

    // MARK: The page

    /// Before the book is saved, closed or read by the service: enters what is being typed, in the window's own fields and in the page, and waits until the
    /// book has it. Otherwise says why not, which the user has been told.
    func settle() async -> String? {
        guard let editing else { return nil }
        let refused = editing.refusals.count
        // While the window has no service its fields take no edit: what is typed there stays, and its banner offers the text.
        if acceptsEdits {
            // Leaving a field enters it. The page's own view is no text of the window.
            if window.firstResponder is NSTextView { window.makeFirstResponder(nil) }
            // A colour is entered once the user pauses.
            for _ in 0..<50 where inspector.uncommittedLoss(in: window.firstResponder) != nil { try? await Task.sleep(for: .milliseconds(20)) }
        }
        await editing.whenDone()
        guard editing.refusals.count == refused else { return editing.refusals.words }
        return await settlePage(always: true)
    }

    /// Ends what the page has open and saves what was typed there. If the page keeps it, says why, which the user has been told.
    /// `always`: also asks a page that has told of nothing: it may have a moment ago.
    func settlePage(always: Bool = false) async -> String? {
        var isAsked = false
        while let page, page.isConnected, pageHasEditor || pageHasEdits || always && !isAsked {
            isAsked = true
            await withCheckedContinuation { continuation in page.afterActions { continuation.resume() } }
            let hasWork = pageHasEditor || pageHasEdits
            do {
                // A page that hangs, or never gets its book, is not to keep a window open that has nothing to lose.
                _ = try await page.request(PageAsksFinishEditing(), timeout: .seconds(hasWork ? 30 : 3), mustGo: true)
                return nil
            } catch let failure as PageFailure where failure.code == .failed || failure.code == .timeout && hasWork {
                report(failure.message)
                NSSound.beep()
                return failure.message
            } catch let failure as PageFailure where failure.code == .timeout { continue } catch { return nil }
        }
        return nil
    }

    /// Why the book cannot be saved now, in the status bar as long as that is so.
    func show(problem: BookError?, hasUnsavedEdits: Bool) {
        guard let problem else {
            if statusBar.problem != nil {
                statusBar.problem = nil
                report("The book can be saved again.")
            }
            return
        }
        let start = hasUnsavedEdits ? "Your last changes are not saved." : "This book cannot be saved now."
        let choices = hasUnsavedEdits ? "If you close the book, you can try again, save a copy or drop the changes." : nil
        let text = [start, problem.localizedDescription, problem.recoverySuggestion, choices].compactMap { $0 }.joined(separator: " ")
        guard statusBar.problem != text else { return }
        statusBar.problem = text
        fputs(text + "\n", stderr)
        NSSound.beep()
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Changes of the book

    /// The previews of these sheets are out of date (nil: all). They are drawn again once whoever draws them has the book, by its number.
    private func sheetsChange(_ number: Int, _ sheets: Set<String>?) {
        changesToShow.append((number, sheets))
        sidebar.markDirty(sheets ?? Set(sidebar.state?.ids ?? []))
        refreshChrome()
    }

    private func show(_ book: ShownBook) {
        guard !coordinator.isClosing else { return }
        var dirty: Set<String>? = []
        for change in changesToShow where change.number <= book.number { dirty = change.sheets.flatMap { dirty?.union($0) } }
        changesToShow.removeAll { $0.number <= book.number }
        bookChanged(BookChanged(revision: book.drawing, previews: book.previews, sidebar: book.sheets), dirty: dirty ?? Set(book.sheets.ids), isEdit: true)
        jobs.note(revision: book.drawing, info: nil)
        if let id = sheetToSelect, let index = book.sheets.ids.firstIndex(of: id) {
            sheetToSelect = nil
            sidebar.navigate(index, animated: true)
        }
        refreshAssetsSoon()
    }

    /// Draws the sheets that are out of date once edits pause: a slider makes many.
    func refreshPreviewsSoon() {
        previewsDue?.cancel()
        let due = DispatchWorkItem { [weak self] in self?.drawOutdatedPreviews() }
        previewsDue = due
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: due)
    }
    /// Draws the sheets that are out of date or have no preview, from the book as it is now.
    func drawOutdatedPreviews() {
        guard !coordinator.isClosing, let ids = sidebar.state?.ids, ids.count == previewURLs.count, ids.count == canvas.document.sheets.count else { return }
        let dirty = Set(ids.indices.filter { sidebar.dirtyIDs.contains(ids[$0]) || !canvas.document.sheets[$0].isReadable })
        if !dirty.isEmpty { beginPreviewPass(previewURLs, first: min(requested, ids.count - 1), refreshing: dirty) }
    }
    private func refreshAssetsSoon() {
        assetsDue?.cancel()
        let due = DispatchWorkItem { [weak self] in self?.refreshAssets() }
        assetsDue = due
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: due)
    }

    // MARK: The panels

    func showLayouts(of sheet: String) {
        guard let panels = editing?.panels else { return }
        Task { [weak self] in
            guard let state = try? await panels.layouts(of: sheet), let self, let index = self.place(of: sheet) else { return }
            self.inspector.applyLayouts(state, for: index)
        }
    }
    func showInspector(of sheet: String, photo: PhotoPlace? = nil) {
        guard let panels = editing?.panels else { return }
        Task { [weak self] in
            guard let state = try? await panels.inspector(of: sheet, photo: photo), let self, let index = self.place(of: sheet) else { return }
            self.inspector.applyInspector(state, for: index)
            self.sidebar.applyBookSettings(state)
        }
    }
    func showAssets() {
        guard let panels = editing?.panels else { return }
        Task { [weak self] in if let state = try? await panels.assets() { self?.apply(assets: state) } }
    }
    /// Only the sheet the user is on is worth showing.
    private func place(of sheet: String) -> Int? {
        guard let ids = sidebar.state?.ids, ids.indices.contains(requested), ids[requested] == sheet else { return nil }
        return requested
    }

    // MARK: Edits of the controls

    func refuseUnsupported() {
        report(BookEditing.unsupported)
        NSSound.beep()
    }

    /// What the sidebar and the toolbar ask for, by the names they have for it.
    func edit(_ op: String, sheet: Int, target: Int, in editing: BookEditing) {
        guard let state = sidebar.state else { return }
        switch op {
        case "undo": editing.undo()
        case "redo": editing.redo()
        case "move": move(sheet, to: target, state, editing)
        // The first and the last spread may have to stay where they are.
        case "start": move(sheet, to: state.movable.firstIndex(of: true) ?? sheet, state, editing)
        case "end": move(sheet, to: state.movable.lastIndex(of: true) ?? sheet, state, editing)
        default: refuseUnsupported()
        }
    }
    private func move(_ sheet: Int, to target: Int, _ state: SidebarState, _ editing: BookEditing) {
        guard sheet != target else { return sidebar.sync() }
        let id = state.ids[sheet]
        var others = state.ids
        others.remove(at: sheet)
        let previous = target > 0 ? others[target - 1] : nil
        guard id != coverID.text, !(target == 0 && state.ids.first == coverID.text) else { return refuseUnsupported() }
        sheetToSelect = id
        editing.begin { [self] in
            if await editing.edit([.moveSpread(ExactString(id), after: previous.flatMap { $0 == coverID.text ? nil : ExactString($0) })], label: "Spread moved") { return }
            sheetToSelect = nil
            sidebar.sync()
        }
    }

    /// `shown`: the choices of the sheet, where they are on show. A page layout on a sheet of two pages is for one of them.
    func switchLayout(of sheet: String, page: String?, to definition: String, shown: LayoutsState?, in editing: BookEditing) {
        editing.begin { [self] in
            var state = shown
            if state == nil { state = try? await editing.panels.layouts(of: sheet) }
            guard let state, let choice = state.choices.first(where: { $0.id == definition }) else { return refuseUnsupported() }
            let side = page ?? state.page
            let isFacing = side != nil || state.choices.first { $0.id == state.current }?.span == "spread"
            await editing.edit([.switchLayout(ExactString(sheet), page: choice.span == "page" && isFacing ? PageSide(rawValue: side ?? "left") : nil, to: ExactString(definition))],
                               label: choice.label)
        }
    }

    /// Has the disk and the service get the book as it is, as an export and the book check need. Otherwise says why not, which the user has been told.
    func bringServiceUpToDate() async -> String? {
        guard let editing else { return nil }
        if let problem = await settle() { return problem }
        var problem: String?
        do {
            try await editing.queue.saveNow(within: 30)
            // With an older book the PDF would not be what is on the screen.
            if await !editing.follower.shows(await editing.session.current.number) { problem = editing.follower.problem }
        } catch { problem = error.localizedDescription }
        if let problem {
            report(problem)
            NSSound.beep()
        }
        return problem
    }
}
