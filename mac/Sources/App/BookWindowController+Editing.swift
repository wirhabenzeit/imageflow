import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowPanels
import ImageFlowUI
import UniformTypeIdentifiers

/// The window and the book it edits (`BookEditing`). An edit does not take the live sheet out of the editor:
/// the page shows what changed where it is, and the panels show it at once. Only the pictures of the sheets follow a moment later.
extension BookWindowController {
    /// Attaches the window to the book it shows. Other windows of the book are attached beside it (`BookEditing.observe`), and what they do is no choice of this one's user.
    func connectEditing() {
        connectEmptyBook()
        var window = BookParticipant()
        window.settlePage = { [weak self] in await self?.settlePage() }
        window.settleTexts = { [weak self] in try await self?.textEditors.settle($0, holds: $1) }
        window.releaseTexts = { [weak self] in self?.textEditors.release() }
        window.work = { [weak self] in self?.work ?? WindowWork() }
        window.hasInput = { [weak self] in self?.hasInput == true }
        window.askConversion = { [weak self] book in
            guard let self, await self.waits(until: { self.bookWindow.isVisible }) else { return nil }
            return await self.conversionQuestion.ask(book, called: (self.document as? BookDocument)?.shownTitle ?? self.bookWindow.title, in: self.bookWindow)
        }
        observation = editing.observe(as: window) { [weak self] in self?.hear($0) }

        var sites = SitesObserver()
        sites.ask = { [weak self] sites in
            // The template can be read before the window is there.
            guard let self, await self.waits(until: { self.bookWindow.isVisible }) else { return false }
            return await self.trustQuestion.ask(sites, in: self.bookWindow)
        }
        sites.onNotice = { [weak self] in self?.report($0) }
        var drawings = DrawingObserver()
        drawings.onProblem = { [weak self] message in
            guard let self, !self.editorBridge.coordinator.isClosing else { return }
            self.report(.drawingProblem(message))
            self.ports.beep()
        }
        drawings.onMended = { [weak self] message in
            guard let self, !self.editorBridge.coordinator.isClosing, self.chrome.shows(.drawingProblem(message)) else { return }
            self.report("Loaded the book as it changed on disk.")
        }
        otherObservations = [editing.sites.observe(sites), editing.drawings.observe(drawings)]

        // What was being written into an original outside the book when the app ended.
        Task { [weak self, editing] in
            for recovery in await editing.recoverLinkedTexts() {
                guard let self, !self.editorBridge.coordinator.isClosing else { return }
                if case .changed = recovery { self.alertSheet("A text was not saved", detail: recovery.words) } else { self.report(recovery.words) }
            }
        }
    }
    /// What happens to the book, whoever did it.
    private func hear(_ event: BookEditing.Event) {
        switch event {
        case .willEdit(let operations):
            // Undo is of whatever came last, on any sheet, unless something is open on this one.
            guard BookEditing.origin == nil || BookEditing.origin === observation else { return }
            hasSelectedSinceEdit = false
            guard let spread = workspace.requestedSheetID else { return }
            if operations?.contains(where: { $0.isAbout(spread) }) ?? editorBridge.pageHasEditor { revealSelection() }
        case .changed(let number, let sheets, let concernsSources): sheetsChange(number, sheets, concernsSources: concernsSources)
        case .drawn(let drawing): show(drawing)
        case .refused(let message):
            report(.refusal(message))
            ports.beep()
        case .notice(let message): report(message)
        case .templateChanged:
            assetSource.outdate()
            panels.templateChanged()
        }
    }
    /// Where what `reader` has read of the book is shown.
    var readPanels: PanelReader.Panels {
        PanelReader.Panels(
            sheets: { [weak self] in self?.show($0) },
            layouts: { [weak self] in self?.inspector.applyLayouts($0.state, revision: $0.revision) },
            inspector: { [weak self] in self?.inspector.applyInspector($0.state, revision: $0.revision.id) },
            kept: { [weak self] in self?.inspector.kept.show($0, of: $1) },
            bookSettings: { [weak self] in self?.sidebar.applyBookSettings($0.state, revision: $0.revision.id) },
            noSheet: { [weak self] in self?.inspector.showNoSheet() },
            needsTiles: { [weak self] in self?.inspector.needsLayoutsForTiles == true })
    }
    /// Waits until this is so of the window or of its book (`stateChanges`), or for as long as `limit`. False if the book is closed first.
    func waits(within limit: TimeInterval? = nil, until isSo: () -> Bool) async -> Bool {
        let end = limit.map { ProcessInfo.processInfo.systemUptime + $0 }
        while !editorBridge.coordinator.isClosing, !isSo() {
            let left = end.map { $0 - ProcessInfo.processInfo.systemUptime }
            if let left, left <= 0 { break }
            do { try await stateChanges.next(within: left.map { .seconds($0) }) } catch { return false }
        }
        return !editorBridge.coordinator.isClosing
    }
    /// Takes this window from the book, which may have others.
    func disconnectEditing() {
        for observation in [observation].compactMap({ $0 }) + otherObservations { observation.cancel() }
        otherObservations = []
        reader.end()
        assetSource.end()
        editing.pictures?.setEditing(false, in: self)
    }

    /// Runs what a control of this window asked for (`BookEditing.begin`).
    func begin(_ work: @escaping @MainActor @Sendable () async -> Void) { editing.begin(for: observation, work) }
    /// An edit that this window could not take.
    func refuse(_ message: String) { editing.refuse(message, for: observation) }

    // MARK: The page

    /// Before the book is saved, closed or printed: enters what is being typed, in the window's own fields and in the page, and waits until the
    /// book has it. Otherwise says why not, which the user has been told.
    func settle() async -> String? { await settle {} }
    /// `step` comes before each thing that is entered or asked of the page, and ends it all by throwing.
    func settle(before step: () throws -> Void) async rethrows -> String? {
        try step()
        let refused = editing.refusals.count
        // Otherwise the fields take no edit: what is typed there stays.
        if acceptsEdits {
            if let problem = try await inspector.enterPending(before: step) { return problem }
            try step()
            // Leaving a field of another panel enters it. The page's own view is no text of the window.
            if bookWindow.firstResponder is NSTextView { _ = bookWindow.makeFirstResponder(nil) }
        } else if let notice = inspector.uncommittedNotice, !toldNotTaken.contains(notice) {
            // The user is told once.
            toldNotTaken.insert(notice)
            report(notice)
            self.ports.beep()
            return notice
        }
        await editing.whenDone()
        guard editing.refusals.count == refused else { return editing.refusals.words }
        return try await settlePage(always: true, before: step)
    }

    /// Ends what is open at the sheet and saves what was typed there: a caption beside its box, and whatever the page has open. If one of them keeps it, says why, which the user has been told.
    /// `always`: also asks a page that has told of nothing: it may have a moment ago.
    func settlePage(always: Bool = false, before step: () throws -> Void) async rethrows -> String? {
        var problem: String?
        if caption.isChanged {
            try step()
            problem = await caption.finish()
        }
        if problem == nil { problem = try await editorBridge.livePage?.settle(always: always, before: step)?.message }
        guard let problem else { return nil }
        report(problem)
        ports.beep()
        return problem
    }
    func settlePage() async -> String? { await settlePage {} }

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
        ports.beep()
        NSAccessibility.post(element: bookWindow, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Changes of the book

    /// The previews of these sheets are out of date (nil: all). They are drawn again once whoever draws them has the book, by its number.
    private func sheetsChange(_ number: Int, _ sheets: Set<String>?, concernsSources: Bool) {
        previews.bookChanged(number, sheets)
        sync?.lookAtWork()
        guard !editorBridge.coordinator.isClosing else { return }
        // What is said of the selected sheet stays as it is after an edit of another one.
        let scope = workspace.refreshScope(for: sheets, concernsSources: concernsSources)
        workspace.outdate(scope.panels)
        if scope.assets { assetSource.outdate() }
        textEditors.refresh()
    }

    /// Shows the sheets of the book as it is now. Their pictures follow with a drawing.
    private func show(_ sheets: ShownSheets) {
        // Before the window has the book, and after it had a later one.
        guard !editorBridge.coordinator.isClosing, let before = workspace.sheets, sheets.number >= workspace.shownSheets?.number ?? 0 else { return }
        showSheetWidth(of: sheets.info)
        let ids = sheets.state.ids, isOther = ids != before.ids
        if let id = editing.sheetToSelect(from: before.ids, to: ids, number: sheets.number, for: observation), !hasSelectedSinceEdit { sheetToSelect = id }
        if sheets.state != before {
            // The pass that draws the first preview has the sheets there were.
            if isOther, canvas.document.sheets.isEmpty || ids.isEmpty { previews.previewTask?.cancel() }
            arrange(sheets, dirty: [], placeholder: isOther ? placeholderSize(of: sheets.info) : nil, animated: true)
        } else { workspace.show(sheets) }
        editorBridge.showPageOutline()
        findPreviews()
        if let drawing = panels.drawing, drawing.number >= sheets.number, !canvas.document.sheets.isEmpty { previews.drawOutdatedSoon() }
        // What a sheet can be made into may depend on where it is.
        if isOther { workspace.outdate([.layouts, .inspector, .kept]) }
        editorBridge.advance()
        if let id = sheetToSelect, ids.contains(id) {
            sheetToSelect = nil
            // This is no choice of the user's: the next of several edits may select another sheet.
            let hasSelected = hasSelectedSinceEdit
            sidebar.navigate(to: id, animated: true)
            hasSelectedSinceEdit = hasSelected
        }
        // With a change that is not heard of yet it is not known whether it concerns them.
        // Nor with one that these sheets lack: they would take what is on show back to an older book, and the ones that have it are on their way.
        if sheets.number == editing.status.number { inspector.bookMoved(to: sheets.revision) }
        showEmptyBook()
    }
    /// A sheet that has no preview yet stands in the canvas with the size of the book's sheets.
    private func placeholderSize(of info: BookInfo) -> CGSize {
        guard let width = info.sheetWidthMM, let height = info.sheetHeightMM, width > 0 else { return CGSize(width: services.previews.width, height: 1600) }
        return CGSize(width: Double(services.previews.width), height: Double(services.previews.width) * height / width)
    }

    /// The book has been drawn, with everything up to the changes the drawing knows of.
    func show(_ drawing: ShownDrawing) {
        guard !editorBridge.coordinator.isClosing, let ids = workspace.sheets?.ids else { return }
        sync?.lookAtWork()
        let dirty = previews.bookDrawn(drawing.number, redraw: drawing.redraw)
        // Of a book whose sheets are not listed yet some may be new. Those that are gone go when they are.
        let isListed = drawing.number <= workspace.shownSheets?.number ?? 0
        workspace.markDirty(dirty.map { isListed ? $0.intersection(ids) : $0 })
        findPreviews()
        editorBridge.coordinator.bookLoaded()
        if canvas.document.sheets.isEmpty {
            // The pass that draws the first preview is not begun again: pictures that come a moment after the book opened leave it mostly as it was.
            if previews.previewTask != nil { previews.changedBeforeShown = true } else if !ids.isEmpty { drawFirstPreviews() }
        } else if drawing.followsEdit { previews.drawOutdatedSoon() } else { previews.drawOutdated() }
        // An edit has had its panels read when it was heard of. With another template or other sites everything is.
        if !drawing.followsEdit || workspace.refreshScope(for: drawing.redraw, concernsSources: false).inspector { workspace.outdate([.layouts, .inspector, .kept]) }
        if !drawing.followsEdit { workspace.outdate([.bookSettings]) }
        editorBridge.advance()
    }
    /// Which of the sheets on show the newest drawing has, and where. The others keep the preview or the placeholder they have.
    func findPreviews() {
        workspace.show(previews: panels.drawing?.previews ?? [:], of: panels.drawing?.id)
        editorBridge.coordinator.undrawn = Set(workspace.sheetIDs.filter { workspace.preview(of: $0).url.isEmpty })
    }

    /// The book is drawn for the first time in this window.
    func showFirst(_ sheets: ShownSheets?) {
        workspace.show(sheets)
        sidebar.sync()
        findPreviews()
        // The book may have changed since these were asked for.
        workspace.outdate([.sheets, .bookSettings])
    }
    /// The first preview gives the canvas its sheets. A book that has just got a sheet more waits for the drawing with that one.
    func drawFirstPreviews() {
        if !editorBridge.coordinator.undrawn.isEmpty, let sheets = workspace.shownSheets {
            arrange(sheets, dirty: nil, placeholder: placeholderSize(of: sheets.info))
            return editorBridge.selectAgain()
        }
        previews.beginPreviewPass(workspace.previewURLs, first: workspace.requestedIndex ?? 0)
    }

    /// Has the user choose a file of one of these types for a setting, and puts it into the book. Its ID, or that of the same file if the book has it.
    func chooseFile(of types: [String]) async -> String? {
        guard acceptsEdits else { return nil }
        let panel = NSOpenPanel()
        panel.title = "Choose File"
        panel.canChooseDirectories = false
        panel.resolvesAliases = true
        panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: String($0.dropFirst())) }
        guard await panel.beginSheetModal(for: bookWindow) == .OK, let url = panel.url else { return nil }
        do { return try await editing.importFile(url.path, mode: assets?.importMode ?? .copy) } catch {
            refuse(error.localizedDescription)
            return nil
        }
    }
    // MARK: Edits of the controls

    func refuseUnsupported() {
        report(BookEditing.unsupported)
        ports.beep()
    }

    /// A command that the book takes for these sheets (`SidebarController.perform`).
    func edit(_ command: SpreadCommand, _ sheets: [String]) {
        guard let state = workspace.sheets else { return }
        // As the Electron editor's New Spread does.
        if command == .newSpread, state.isWithoutSpreads { return startBook { $0.layouts.first.map { ([$0.operation], "Added " + $0.label) } } }
        if sheets.count > 1 { return editTogether(command, sheets) }
        guard let sheet = sheets.first, let place = state.ids.firstIndex(of: sheet) else { return }
        switch command {
        case .move(let other): move(sheet, after: other, state)
        case .moveUp: move(sheet, to: place - 1, state)
        case .moveDown: move(sheet, to: place + 1, state)
        // The first and the last spread may have to stay where they are.
        case .moveToStart: move(sheet, to: state.rows.firstIndex(where: \.isMovable) ?? place, state)
        case .moveToEnd: move(sheet, to: state.rows.lastIndex(where: \.isMovable) ?? place, state)
        case .newSpread, .duplicate, .delete, .swapPages: change(command, sheet)
        case .chooseLayout, .toggleCover: refuseUnsupported()
        }
    }
    /// Shows what an empty book can start with, in place of its sheets or below its cover, as long as it has no spreads.
    func showEmptyBook() {
        guard workspace.sheets?.isWithoutSpreads == true else { return emptyBook.show(nil) }
        Task { [weak self, editing] in
            var problem: String?, choices: FirstSpreads?
            do { choices = try await editing.queue.firstSpreads() } catch { problem = error.localizedDescription }
            guard let self, self.workspace.sheets?.isWithoutSpreads == true else { return }
            self.emptyBook.show(choices, problem: problem, belowCover: self.workspace.sheets?.ids.isEmpty == false)
        }
    }
    func connectEmptyBook() {
        emptyBook.onOpening = { [weak self] in
            guard let self, self.acceptsEdits else { return }
            self.startBook { ($0.opening, "Added the template's opening spreads") }
        }
        emptyBook.onLayout = { [weak self] index in
            guard let self, self.acceptsEdits else { return }
            self.startBook { $0.layouts.indices.contains(index) ? ([$0.layouts[index].operation], "Added " + $0.layouts[index].label) : nil }
        }
    }
    private func startBook(_ choose: @escaping (FirstSpreads) -> ([EditOperation], String)?) {
        let shown = workspace.shownSheets?.revision
        begin { [editing] in
            guard let first = try? await editing.queue.firstSpreads(), let (operations, label) = choose(first), !operations.isEmpty else {
                return editing.refuse("This template has no layout that can start a book.")
            }
            await editing.editSheets(operations, label: label, basedOn: shown, ifStale: .applyIfEmpty)
        }
    }

    /// Each names the spread by its id and means the same whatever else has changed: a spread that is gone by then is refused by the command.
    private func change(_ command: SpreadCommand, _ id: String) {
        guard id != coverID.text else { return ports.beep() }
        let spread = ExactString(id), shown = workspace.shownSheets?.revision
        // What is typed for the spread goes with its copy.
        inspector.commitPending()
        let standIn = command == .swapPages ? showSwapped(id) : nil
        begin { [self] in
            switch command {
            case .newSpread:
                guard let operation = try? await editing.queue.newSpread(behind: id) else { return editing.refuse("No layout of this book fits after this spread.") }
                await editing.editSheets([operation], label: "Spread added", basedOn: shown, ifStale: .apply)
            case .duplicate: await editing.editSheets([.duplicateSpread(spread)], label: "Spread duplicated", basedOn: shown, ifStale: .apply)
            case .delete: await editing.editSheets([.removeSpread(spread)], label: "Spread deleted", basedOn: shown, ifStale: .apply)
            case .swapPages:
                let isSwapped = await editing.edit([.swapPages(spread)], label: "Pages swapped", basedOn: shown, ifStale: .apply)
                self.pagesSwapped(standIn, isSwapped ? editing.lastApplied : nil)
            case .moveUp, .moveDown, .moveToStart, .moveToEnd, .move, .chooseLayout, .toggleCover: refuseUnsupported()
            }
        }
    }
    /// The same for several selected spreads, as one step of Undo.
    private func editTogether(_ command: SpreadCommand, _ ids: [String]) {
        let spreads = ids.map { ExactString($0) }, shown = workspace.shownSheets?.revision, count = "\(ids.count) spreads "
        inspector.commitPending()
        begin { [self] in
            switch command {
            case .delete: await editing.editSheets(spreads.map { .removeSpread($0) }, label: count + "deleted", basedOn: shown, ifStale: .apply)
            case .duplicate:
                sidebar.model.selectsNewSheets = true
                if await editing.editSheets(spreads.map { .duplicateSpread($0) }, label: count + "duplicated", basedOn: shown, ifStale: .apply) { return }
                sidebar.model.selectsNewSheets = false
            default:
                guard let direction = SpreadDirection(command) else { return refuseUnsupported() }
                // The canvas goes along with the sheet on show. Left behind, it would show whatever now stands there.
                sheetToSelect = workspace.requestedSheetID
                if await editing.edit([.moveSpreads(spreads, to: direction)], label: count + "moved", basedOn: shown, ifStale: .apply) { return }
                sheetToSelect = nil
            }
        }
    }
    private func move(_ sheet: String, to target: Int, _ state: SheetList) {
        let others = state.ids.filter { $0 != sheet }
        guard target == 0 || others.indices.contains(target - 1) else { return sidebar.sync() }
        move(sheet, after: target > 0 ? others[target - 1] : nil, state)
    }
    private func move(_ id: String, after previous: String?, _ state: SheetList) {
        guard previous != state.ids.firstIndex(of: id).flatMap({ $0 > 0 ? state.ids[$0 - 1] : nil }) else { return sidebar.sync() }
        guard id != coverID.text, !(previous == nil && state.ids.first == coverID.text) else { return refuseUnsupported() }
        sheetToSelect = id
        let shown = workspace.shownSheets?.revision
        begin { [self] in
            // It names both spreads by their ids.
            if await editing.edit([.moveSpread(ExactString(id), after: previous.flatMap { $0 == coverID.text ? nil : ExactString($0) })], label: "Spread moved",
                                  basedOn: shown, ifStale: .apply) { return }
            sheetToSelect = nil
            sidebar.sync()
        }
    }

    /// What the layout picker calls the blank page (`LayoutChoice.id`).
    private static let blankPage = "__blank__"
    /// `shown`: the choices of the sheet, where they are on show. A page layout on a sheet of two pages is for one of them.
    /// `ifStale`: whether the choice means the same whatever the sheet has by then.
    func switchLayout(of sheet: String, page: PageSide?, to definition: String, shown: PanelAnswer<LayoutsState>?, ifStale: EditRequest.StaleRule) {
        begin { [self] in
            var answer = shown
            // Read anew, the choices are of the book with what the page still had to enter. The user has been told if that failed.
            if answer == nil, await editing.settlePages() != nil { return }
            if answer == nil { answer = try? await panels.layouts(of: sheet, page: page) }
            guard let answer else { return refuseUnsupported() }
            let state = answer.state
            var choice = state.choices.first { $0.id == definition }.map { (label: $0.label, span: $0.span) }
            // Another variant of the family that has a tile.
            if choice == nil { choice = await panels.layout(definition) }
            guard let choice else { return refuseUnsupported() }
            let side = page ?? state.page
            let isFacing = side != nil || state.choices.first { $0.id == state.current }?.span == .spread
            let target = choice.span == .page && isFacing ? side ?? .left : nil
            let operation: EditOperation = definition == Self.blankPage ? .clearPage(ExactString(sheet), target ?? .left)
                : .switchLayout(ExactString(sheet), page: target, to: ExactString(definition))
            if await editing.edit([operation],
                               label: choice.label, basedOn: answer.revision, ifStale: ifStale) { return }
            inspector.showBook()
        }
    }
}

private extension SpreadDirection {
    init?(_ command: SpreadCommand) {
        switch command {
        case .moveUp: self = .up
        case .moveDown: self = .down
        case .moveToStart: self = .start
        case .moveToEnd: self = .end
        default: return nil
        }
    }
}
