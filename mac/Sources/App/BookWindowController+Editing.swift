import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import UniformTypeIdentifiers

/// A window whose book the app edits itself (`BookEditing`). An edit does not take the live sheet out of the editor, as one of the document service does:
/// the page shows what changed where it is, and the panels follow a moment later.
extension BookWindowController {
    func connectEditing() {
        guard let editing else { return }
        connectEmptyBook()
        editing.settlePage = { [weak self] in await self?.settlePage() }
        editing.onRefusal = { [weak self] message in
            self?.report(message)
            NSSound.beep()
        }
        editing.onChange = { [weak self] in self?.sheetsChange($0, $1, concernsSources: $2) }
        editing.panels.onBook = { [weak self] in self?.show($0) }
        editing.panels.onNews = { [weak self] news in
            guard let self, !self.coordinator.isClosing else { return }
            if news != .marks { self.refreshLayouts() }
            if news != .tiles { self.refreshInspector() }
        }
        assetStrip.showsStates = true
        editing.assets.onChange = { [weak self] in self?.refreshAssetsSoon() }
        editing.pictures?.onProgress = { [weak self] in self?.jobs.previewProgress(PreviewProgress(done: $0?.done, total: $0?.total)) }
        editing.follower.onMoved = { [weak self] in Task { await self?.bookMoved() } }
        editing.follower.onProblem = { [weak self] message in
            guard let self, !self.coordinator.isClosing else { return }
            self.report(message)
            NSSound.beep()
        }
        editing.follower.onMended = { [weak self] message in
            guard let self, !self.coordinator.isClosing, self.status.stringValue == message else { return }
            self.report("Loaded the book as it changed on disk.")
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
            if let problem = await inspector.enterPending() { return problem }
            // Leaving a field of another panel enters it. The page's own view is no text of the window.
            if window.firstResponder is NSTextView { window.makeFirstResponder(nil) }
        } else if let loss = inspector.uncommittedLoss(in: window.firstResponder), !lostRequests.contains(loss) {
            // The user is told once. From then on the window keeps the value as it does one that the end of the service cut off.
            lostRequests.append(loss)
            report(loss.notice)
            NSSound.beep()
            return loss.notice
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
    private func sheetsChange(_ number: Int, _ sheets: Set<String>?, concernsSources: Bool) {
        jobs.bookOutdated()
        changesToShow.append((number, sheets, concernsSources))
        sidebar.markDirty(sheets ?? Set(sidebar.state?.ids ?? []))
        refreshChrome()
        guard !coordinator.isClosing else { return }
        refreshLayouts()
        refreshInspector()
    }

    private func show(_ book: ShownBook) {
        guard !coordinator.isClosing else { return }
        var dirty: Set<String>? = []
        for change in changesToShow where change.number <= book.number {
            dirty = change.sheets.flatMap { dirty?.union($0) }
            if change.concernsSources { assetsOutdated = true }
        }
        changesToShow.removeAll { $0.number <= book.number }
        if let id = editing?.sheetToSelect(from: sidebar.state?.ids ?? [], to: book.sheets.ids, number: book.number) { sheetToSelect = id }
        bookChanged(BookChanged(revision: book.drawing, previews: book.previews, sidebar: book.sheets), dirty: dirty ?? Set(book.sheets.ids), isEdit: true)
        jobs.note(revision: book.drawing, info: nil, isEdit: true)
        if let id = sheetToSelect, let index = book.sheets.ids.firstIndex(of: id) {
            sheetToSelect = nil
            sidebar.navigate(index, animated: true)
        }
        if assetsOutdated { refreshAssetsSoon() }
        showEmptyBook()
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
        // One that waits already takes this in. Put off each time, it would never come while pictures arrive.
        guard assetsDue == nil, let editing else { return }
        let due = DispatchWorkItem { [weak self] in
            self?.assetsDue = nil
            self?.refreshAssets()
        }
        assetsDue = due
        DispatchQueue.main.asyncAfter(deadline: .now() + editing.assets.pause, execute: due)
    }

    // MARK: The panels

    func showLayouts(of sheet: String) {
        guard let panels = editing?.panels else { return }
        let turn = inspector.layoutsTurn.ask()
        Task { [weak self] in
            guard let answer = try? await panels.layouts(of: sheet), let self, let index = self.place(of: sheet), self.inspector.layoutsTurn.takes(turn) else { return }
            self.inspector.applyLayouts(answer.state, for: index, revision: answer.revision)
        }
    }
    /// With the photo that is selected there, if there is one.
    func showInspector(of sheet: String) {
        guard let panels = editing?.panels else { return }
        inspector.kept.show(sheet)
        let photo = inspector.selectedPlace(on: sheet)
        let turn = inspector.inspectorTurn.ask()
        Task { [weak self] in
            guard let answer = try? await panels.inspector(of: sheet, photo: photo), let self, let index = self.place(of: sheet), self.inspector.inspectorTurn.takes(turn) else { return }
            self.inspector.applyInspector(answer.state, for: index, revision: answer.revision.id)
            self.sidebar.applyBookSettings(answer.state, revision: answer.revision.id)
        }
    }
    /// Has the user choose a file of one of these types for a setting, and puts it into the book. Its ID, or that of the same file if the book has it.
    func chooseFile(of types: [String]) async -> String? {
        guard let editing, acceptsEdits else { return nil }
        let panel = NSOpenPanel()
        panel.title = "Choose File"
        panel.canChooseDirectories = false
        panel.resolvesAliases = true
        panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: String($0.dropFirst())) }
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return nil }
        do { return try await editing.importFile(url.path, mode: assets?.importPolicy ?? "copy") } catch {
            editing.refuse(error.localizedDescription)
            return nil
        }
    }
    func showAssets() {
        guard let source = editing?.assets else { return }
        // One at a time: the later one knows more.
        guard !isReadingAssets else { return assetsOutdated = true }
        (isReadingAssets, assetsOutdated) = (true, false)
        Task { [weak self] in
            let state = await source.state()
            guard let self, !self.coordinator.isClosing else { return }
            self.isReadingAssets = false
            if let state, state != self.assets { self.apply(assets: state) }
            if self.assetsOutdated { self.refreshAssetsSoon() }
        }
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
        case "undo": return editing.undo()
        case "redo": return editing.redo()
        // As the Electron editor's New Spread does.
        case "add" where state.isWithoutSpreads: return startBook(editing) { $0.layouts.first.map { ([$0.operation], "Added " + $0.label) } }
        default: break
        }
        // A book without sheets has nothing else to edit.
        guard state.ids.indices.contains(sheet), state.ids.indices.contains(target) else { return }
        switch op {
        case "move": move(sheet, to: target, state, editing)
        // The first and the last spread may have to stay where they are.
        case "start": move(sheet, to: state.movable.firstIndex(of: true) ?? sheet, state, editing)
        case "end": move(sheet, to: state.movable.lastIndex(of: true) ?? sheet, state, editing)
        case "add", "duplicate", "delete", "swap": change(op, state.ids[sheet], editing)
        default: refuseUnsupported()
        }
    }
    /// Shows what an empty book can start with, in place of its sheets or below its cover, as long as it has no spreads.
    func showEmptyBook() {
        guard let editing, sidebar.state?.isWithoutSpreads == true else { return emptyBook.show(nil) }
        emptyBook.isEnabled = acceptsEdits
        Task { [weak self] in
            var problem: String?, choices: FirstSpreads?
            do { choices = try await editing.queue.firstSpreads() } catch { problem = error.localizedDescription }
            guard let self, self.sidebar.state?.isWithoutSpreads == true else { return }
            self.emptyBook.show(choices, problem: problem, belowCover: self.sidebar.state?.ids.isEmpty == false)
        }
    }
    func connectEmptyBook() {
        emptyBook.onOpening = { [weak self] in
            guard let self, let editing = self.editing, self.acceptsEdits else { return }
            self.startBook(editing) { ($0.opening, "Added the template's opening spreads") }
        }
        emptyBook.onLayout = { [weak self] index in
            guard let self, let editing = self.editing, self.acceptsEdits else { return }
            self.startBook(editing) { $0.layouts.indices.contains(index) ? ([$0.layouts[index].operation], "Added " + $0.layouts[index].label) : nil }
        }
    }
    private func startBook(_ editing: BookEditing, _ choose: @escaping (FirstSpreads) -> ([EditOperation], String)?) {
        let shown = editing.panels.shown
        editing.begin {
            guard let first = try? await editing.queue.firstSpreads(), let (operations, label) = choose(first), !operations.isEmpty else {
                return editing.refuse("This template has no layout that can start a book.")
            }
            await editing.editSheets(operations, label: label, basedOn: shown, ifStale: .applyIfEmpty)
        }
    }

    /// Each names the spread by its id and means the same whatever else has changed: a spread that is gone by then is refused by the command.
    private func change(_ op: String, _ id: String, _ editing: BookEditing) {
        guard id != coverID.text else { return NSSound.beep() }
        let spread = ExactString(id), shown = editing.panels.shown
        // What is typed for the spread goes with its copy.
        inspector.commitPending()
        editing.begin {
            switch op {
            case "add":
                guard let operation = try? await editing.queue.newSpread(behind: spread) else { return editing.refuse("No layout of this book fits after this spread.") }
                await editing.editSheets([operation], label: "Spread added", basedOn: shown, ifStale: .apply)
            case "duplicate": await editing.editSheets([.duplicateSpread(spread)], label: "Spread duplicated", basedOn: shown, ifStale: .apply)
            case "delete": await editing.editSheets([.removeSpread(spread)], label: "Spread deleted", basedOn: shown, ifStale: .apply)
            default: await editing.edit([.swapPages(spread)], label: "Pages swapped", basedOn: shown, ifStale: .apply)
            }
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
        let shown = editing.panels.shown
        editing.begin { [self] in
            // It names both spreads by their ids.
            if await editing.edit([.moveSpread(ExactString(id), after: previous.flatMap { $0 == coverID.text ? nil : ExactString($0) })], label: "Spread moved",
                                  basedOn: shown, ifStale: .apply) { return }
            sheetToSelect = nil
            sidebar.sync()
        }
    }

    /// What the layout picker calls the blank page (`LayoutChoice.id` of src/service-protocol.ts).
    private static let blankPage = "__blank__"
    /// `shown`: the choices of the sheet, where they are on show. A page layout on a sheet of two pages is for one of them.
    /// `ifStale`: whether the choice means the same whatever the sheet has by then.
    func switchLayout(of sheet: String, page: String?, to definition: String, shown: PanelAnswer<LayoutsState>?, ifStale: EditRequest.StaleRule, in editing: BookEditing) {
        editing.begin { [self] in
            var answer = shown
            if answer == nil { answer = try? await editing.panels.layouts(of: sheet) }
            guard let answer, case let state = answer.state else { return refuseUnsupported() }
            var choice = state.choices.first { $0.id == definition }.map { (label: $0.label, span: $0.span) }
            // Another variant of the family that has a tile.
            if choice == nil { choice = await editing.panels.layout(definition) }
            guard let choice else { return refuseUnsupported() }
            let side = page ?? state.page
            let isFacing = side != nil || state.choices.first { $0.id == state.current }?.span == "spread"
            let target = choice.span == "page" && isFacing ? PageSide(rawValue: side ?? "left") ?? .left : nil
            let operation: EditOperation = definition == Self.blankPage ? .clearPage(ExactString(sheet), target ?? .left)
                : .switchLayout(ExactString(sheet), page: target, to: ExactString(definition))
            if await editing.edit([operation],
                               label: choice.label, basedOn: answer.revision, ifStale: ifStale) { return }
            inspector.showBook()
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
