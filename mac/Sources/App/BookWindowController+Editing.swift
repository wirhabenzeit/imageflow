import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowUI
import UniformTypeIdentifiers

/// The window and the book it edits (`BookEditing`). An edit does not take the live sheet out of the editor:
/// the page shows what changed where it is, and the panels show it at once. Only the pictures of the sheets follow a moment later.
extension BookWindowController {
    /// Attaches the window to the book it shows. Other windows of the book are attached beside it (`BookEditing.observe`), and what they do is no choice of this one's user.
    func connectEditing() {
        connectEmptyBook()
        var book = BookObserver()
        book.settlePage = { [weak self] in await self?.settlePage() }
        // Undo is of whatever came last, on any sheet, unless something is open on this one.
        book.willEdit = { [weak self] operations in
            guard let self, BookEditing.origin == nil || BookEditing.origin === self.observation else { return }
            self.hasSelectedSinceEdit = false
            guard let spread = self.selectedSpread else { return }
            if operations?.contains(where: { $0.isAbout(ExactString(spread)) }) ?? self.pageHasEditor { self.revealSelection() }
        }
        book.settleTexts = { [weak self] in try await self?.textEditors.settle($0, holds: $1) }
        book.releaseTexts = { [weak self] in self?.textEditors.release() }
        book.onCopied = { [weak self] progress in
            self?.jobs.importing = progress.map {
                JobProgress(text: $0.stage == .preparing ? "Preparing original \(min($0.done + 1, $0.total)) of \($0.total)…" : "Copying \($0.done) of \($0.total) into the book…", done: $0.done, total: $0.total,
                                cancel: $0.stage != .importing)
            }
            self?.assetManager?.show(progress: self?.jobs.importing?.text)
        }
        book.onRefusal = { [weak self] message in
            self?.report(message)
            QuietChecks.beep()
        }
        book.onNotice = { [weak self] in self?.report($0) }
        book.askConversion = { [weak self] book in
            while let self, !self.bookWindow.isVisible, !self.coordinator.isClosing { try? await Task.sleep(for: .milliseconds(100)) }
            guard let self, !self.coordinator.isClosing else { return nil }
            return await self.conversionQuestion.ask(book, called: (self.document as? BookDocument)?.shownTitle ?? self.bookWindow.title, in: self.bookWindow)
        }
        book.onChange = { [weak self] in self?.sheetsChange($0, $1, concernsSources: $2) }
        book.onMarks = { [weak self] in self?.panels.take($0) }
        book.onNames = { [weak self] in self?.panels.take($0) }
        book.onTemplateChanged = { [weak self] in
            self?.assetSource.templateChanged()
            self?.panels.templateChanged()
        }
        observation = editing.observe(book)

        panels.onDrawing = { [weak self] in self?.show($0) }
        panels.onNews = { [weak self] news in
            guard let self, !self.coordinator.isClosing else { return }
            if news == .template || news == .names { self.refreshSheets() }
            if news == .template || news == .tiles && self.inspector.needsLayoutsForTiles { self.refreshLayouts() }
            if news == .template || news == .marks { self.refreshInspector() }
            if news == .template { self.refreshBookSettings() }
        }
        assetSource.onChange = { [weak self] in self?.refreshAssetsSoon() }

        var sites = SitesObserver()
        sites.ask = { [weak self] sites in
            // The template can be read before the window is there.
            while let self, !self.bookWindow.isVisible, !self.coordinator.isClosing { try? await Task.sleep(for: .milliseconds(100)) }
            guard let self, !self.coordinator.isClosing else { return false }
            return await self.trustQuestion.ask(sites, in: self.bookWindow)
        }
        sites.onNotice = { [weak self] in self?.report($0) }
        var pictures = PicturesObserver()
        pictures.onProgress = { [weak self] in self?.jobs.previewProgress(done: $0?.done, total: $0?.total) }
        var drawings = DrawingObserver()
        drawings.onProblem = { [weak self] message in
            guard let self, !self.coordinator.isClosing else { return }
            self.report(message)
            QuietChecks.beep()
        }
        drawings.onMended = { [weak self] message in
            guard let self, !self.coordinator.isClosing, self.statusText == message else { return }
            self.report("Loaded the book as it changed on disk.")
        }
        otherObservations = [editing.sites.observe(sites), editing.drawings.observe(drawings)] + [editing.pictures?.observe(pictures)].compactMap { $0 }

        // What was being written into an original outside the book when the app ended.
        Task { [weak self, editing] in
            for recovery in await editing.recoverLinkedTexts() {
                guard let self, !self.coordinator.isClosing else { return }
                if case .changed = recovery { self.alertSheet("A text was not saved", detail: recovery.words) } else { self.report(recovery.words) }
            }
        }
    }
    /// Takes this window from the book, which may have others.
    func disconnectEditing() {
        for observation in [observation].compactMap({ $0 }) + otherObservations { observation.cancel() }
        otherObservations = []
        panels.end()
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
    /// `endsPage`: whether what is open in the page is to end, too.
    func settle(endsPage: Bool = true) async -> String? {
        let refused = editing.refusals.count
        // Otherwise the fields take no edit: what is typed there stays.
        if acceptsEdits {
            if let problem = await inspector.enterPending() { return problem }
            // Leaving a field of another panel enters it. The page's own view is no text of the window.
            if bookWindow.firstResponder is NSTextView { _ = bookWindow.makeFirstResponder(nil) }
        } else if let notice = inspector.uncommittedNotice, !toldNotTaken.contains(notice) {
            // The user is told once.
            toldNotTaken.insert(notice)
            report(notice)
            QuietChecks.beep()
            return notice
        }
        await editing.whenDone()
        guard editing.refusals.count == refused else { return editing.refusals.words }
        return endsPage ? await settlePage(always: true) : nil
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
                QuietChecks.beep()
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
        QuietChecks.beep()
        NSAccessibility.post(element: bookWindow, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Changes of the book

    /// The previews of these sheets are out of date (nil: all). They are drawn again once whoever draws them has the book, by its number.
    private func sheetsChange(_ number: Int, _ sheets: Set<String>?, concernsSources: Bool) {
        jobs.bookOutdated()
        changesToShow.append((number, sheets))
        sidebar.markDirty(sheets ?? Set(sidebar.state?.ids ?? []))
        refreshChrome()
        guard !coordinator.isClosing else { return }
        lastChange = number
        // What is said of the selected sheet stays as it is after an edit of another one.
        let scope = workspace.refreshScope(for: sheets, concernsSources: concernsSources)
        if scope.sheets { refreshSheets() }
        if scope.layouts { refreshLayouts() }
        if scope.inspector { refreshInspector() }
        if scope.bookSettings { refreshBookSettings() }
        if scope.assets { refreshAssetsSoon() }
        textEditors.refresh()
    }

    /// Shows the sheets of the book as it is now. Their pictures follow with a drawing.
    func refreshSheets() {
        let panels = self.panels
        Task { [weak self] in
            guard let sheets = try? await panels.sheets() else { return }
            self?.show(sheets)
        }
    }
    private func show(_ sheets: ShownSheets) {
        // Before the window has the book, and after it had a later one.
        guard !coordinator.isClosing, let before = sidebar.state, sheets.number >= shownSheets?.number ?? 0 else { return }
        let page = workspace.requestedPage
        shownSheets = sheets
        jobs.note(revision: nil, info: sheets.info)
        showSheetWidth()
        let ids = sheets.state.ids, isOther = ids != before.ids
        if let id = editing.sheetToSelect(from: before.ids, to: ids, number: sheets.number, for: observation), !hasSelectedSinceEdit { sheetToSelect = id }
        if sheets.state != before {
            // The pass that draws the first preview has the sheets there were.
            if isOther, canvas.document.sheets.isEmpty || ids.isEmpty { previewTask?.cancel() }
            arrange(sheets.state, dirty: [], placeholder: isOther ? placeholderSize : nil, animated: true)
        }
        showPageOutline()
        findPreviews()
        if let drawing = panels.drawing, drawing.number >= sheets.number, !canvas.document.sheets.isEmpty { refreshPreviewsSoon() }
        // A sheet that has a layout for each page now, or one for both, is another place too.
        followPage()
        if isOther || workspace.requestedPage != page { refreshSheetPanels() }
        advance()
        if let id = sheetToSelect, let index = ids.firstIndex(of: id) {
            sheetToSelect = nil
            // This is no choice of the user's: the next of several edits may select another sheet.
            let hasSelected = hasSelectedSinceEdit
            sidebar.navigate(index, animated: true)
            hasSelectedSinceEdit = hasSelected
        }
        // With a change that is not heard of yet it is not known whether it concerns them.
        // Nor with one that these sheets lack: they would take what is on show back to an older book, and the ones that have it are on their way.
        if sheets.number == lastChange { inspector.bookMoved(to: sheets.revision) }
        showEmptyBook()
    }
    /// A sheet that has no preview yet stands in the canvas with the size of the book's sheets.
    private var placeholderSize: CGSize {
        guard let info = shownSheets?.info, let width = info.sheetWidthMM, let height = info.sheetHeightMM, width > 0 else { return CGSize(width: PreviewCache.width, height: 1600) }
        return CGSize(width: Double(PreviewCache.width), height: Double(PreviewCache.width) * height / width)
    }

    /// The book has been drawn, with everything up to the changes the drawing knows of.
    func show(_ drawing: ShownDrawing) {
        guard !coordinator.isClosing, let ids = sidebar.state?.ids else { return }
        if BookJobs.automated { changesHeard.append(drawing.redraw.map { $0.sorted() as Any } ?? "all") }
        var dirty = drawing.redraw
        for change in changesToShow where change.number <= drawing.number { dirty = change.sheets.flatMap { dirty?.union($0) } }
        changesToShow.removeAll { $0.number <= drawing.number }
        // Of a book whose sheets are not listed yet some may be new. Those that are gone go when they are.
        let isListed = drawing.number <= shownSheets?.number ?? 0
        sidebar.markDirty(dirty.map { isListed ? $0.intersection(ids) : $0 } ?? Set(ids))
        currentRevision = drawing.id
        findPreviews()
        jobs.note(revision: drawing.id, info: nil, isEdit: drawing.followsEdit)
        coordinator.bookLoaded()
        if canvas.document.sheets.isEmpty {
            // The pass that draws the first preview is not begun again: pictures that come a moment after the book opened leave it mostly as it was.
            if previewTask != nil { changedBeforeShown = true } else if !ids.isEmpty { drawFirstPreviews() }
        } else if drawing.followsEdit { refreshPreviewsSoon() } else { drawOutdatedPreviews() }
        // An edit has had its panels read when it was heard of. With another template or other sites everything is.
        if !drawing.followsEdit || workspace.refreshScope(for: drawing.redraw, concernsSources: false).inspector { refreshSheetPanels() }
        if !drawing.followsEdit { refreshBookSettings() }
        advance()
    }
    /// Which of the sheets on show the newest drawing has, and where. The others keep the preview or the placeholder they have.
    func findPreviews() {
        let previews = panels.drawing?.previews ?? [:], ids = sidebar.state?.ids ?? []
        previewURLs = ids.map { previews[$0] ?? "" }
        coordinator.undrawn = Set(ids.indices.filter { previewURLs[$0].isEmpty })
    }

    /// The book is drawn for the first time in this window.
    func showFirst(_ sheets: ShownSheets?) {
        shownSheets = sheets
        sidebar.accept(sheets?.state ?? SidebarState(ids: [], movable: [], swappable: []))
        followPage()
        findPreviews()
        currentRevision = panels.drawing?.id
        // They are about no sheet, and there may be none.
        refreshBookSettings()
        // The book may have changed since these were asked for.
        refreshSheets()
    }
    /// The first preview gives the canvas its sheets. A book that has just got a sheet more waits for the drawing with that one.
    func drawFirstPreviews() {
        guard coordinator.undrawn.isEmpty else {
            arrange(sidebar.state!, dirty: nil, placeholder: placeholderSize)
            return select(requested)
        }
        beginPreviewPass(previewURLs, first: requested)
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
        let dirty = Set(ids.indices.filter { !previewURLs[$0].isEmpty && (sidebar.dirtyIDs.contains(ids[$0]) || !canvas.document.sheets[$0].isReadable) })
        if !dirty.isEmpty { beginPreviewPass(previewURLs, first: min(requested, ids.count - 1), refreshing: dirty) }
    }
    private func refreshAssetsSoon() {
        // One that waits already takes this in. Put off each time, it would never come while pictures arrive.
        guard assetsDue == nil else { return }
        let due = DispatchWorkItem { [weak self] in
            self?.assetsDue = nil
            self?.showAssets()
        }
        assetsDue = due
        DispatchQueue.main.asyncAfter(deadline: .now() + assetSource.pause, execute: due)
    }

    // MARK: The panels

    func showLayouts(of sheet: String) {
        let panels = self.panels
        let page = workspace.requestedPage, reading = workspace.read(.layouts, of: sheet, page: page)
        Task { [weak self] in
            guard let answer = try? await panels.layouts(of: sheet, page: page), let self, self.workspace.takes(reading) else { return }
            self.inspector.applyLayouts(answer.state, revision: answer.revision)
        }
    }
    /// With the photo that is selected there, if there is one.
    func showInspector(of sheet: String) {
        let panels = self.panels
        inspector.kept.show(sheet)
        let photo = inspector.selectedPlace(on: sheet)
        let page = workspace.requestedPage, reading = workspace.read(.inspector, of: sheet, page: page)
        Task { [weak self] in
            guard let answer = try? await panels.inspector(of: sheet, page: page, photo: photo), let self, self.workspace.takes(reading) else { return }
            self.inspector.applyInspector(answer.state, revision: answer.revision.id)
        }
    }
    /// Reads the settings of the whole book, whatever sheet is selected, and in a book without any.
    func refreshBookSettings() {
        guard !coordinator.isClosing else { return }
        let panels = self.panels, reading = workspace.read(.bookSettings)
        Task { [weak self] in
            guard let answer = try? await panels.bookSettings(), let self, self.workspace.takes(reading) else { return }
            self.sidebar.applyBookSettings(answer.state, revision: answer.revision.id)
        }
    }
    /// The layout picker and the Inspector, which are both about the selected sheet or page.
    func refreshSheetPanels() {
        refreshLayouts()
        refreshInspector()
    }
    /// The workspace knows which page of the sheet is selected. If it is another one than before, the panels are to be read for it.
    func followPage() { workspace.request(page: selectedPage) }
    /// The Inspector is about something else on the same sheet: answers that were on their way are not taken any more, so what they were asked for is read again.
    func readUnsettledPanels() {
        if !workspace.isSettled(.layouts) { refreshLayouts() }
        if !workspace.isSettled(.inspector) { refreshInspector() }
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
        do { return try await editing.importFile(url.path, mode: assets?.importPolicy ?? "copy") } catch {
            refuse(error.localizedDescription)
            return nil
        }
    }
    func showAssets() {
        let source = assetSource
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
    // MARK: Edits of the controls

    func refuseUnsupported() {
        report(BookEditing.unsupported)
        QuietChecks.beep()
    }

    /// A command that the book takes for these sheets (`SidebarController.perform`).
    func edit(_ command: SpreadCommand, _ sheets: [String]) {
        guard let state = sidebar.state else { return }
        // As the Electron editor's New Spread does.
        if command == .newSpread, state.isWithoutSpreads { return startBook { $0.layouts.first.map { ([$0.operation], "Added " + $0.label) } } }
        if sheets.count > 1 { return editTogether(command, sheets) }
        guard let sheet = sheets.first, let place = state.ids.firstIndex(of: sheet) else { return }
        switch command {
        case .move(let other): move(sheet, after: other, state)
        case .moveUp: move(sheet, to: place - 1, state)
        case .moveDown: move(sheet, to: place + 1, state)
        // The first and the last spread may have to stay where they are.
        case .moveToStart: move(sheet, to: state.movable.firstIndex(of: true) ?? place, state)
        case .moveToEnd: move(sheet, to: state.movable.lastIndex(of: true) ?? place, state)
        case .newSpread, .duplicate, .delete, .swapPages: change(command, sheet)
        case .chooseLayout, .toggleCover: refuseUnsupported()
        }
    }
    /// Shows what an empty book can start with, in place of its sheets or below its cover, as long as it has no spreads.
    func showEmptyBook() {
        guard sidebar.state?.isWithoutSpreads == true else { return emptyBook.show(nil) }
        emptyBook.isEnabled = acceptsEdits
        Task { [weak self, editing] in
            var problem: String?, choices: FirstSpreads?
            do { choices = try await editing.queue.firstSpreads() } catch { problem = error.localizedDescription }
            guard let self, self.sidebar.state?.isWithoutSpreads == true else { return }
            self.emptyBook.show(choices, problem: problem, belowCover: self.sidebar.state?.ids.isEmpty == false)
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
        let shown = shownSheets?.revision
        begin { [editing] in
            guard let first = try? await editing.queue.firstSpreads(), let (operations, label) = choose(first), !operations.isEmpty else {
                return editing.refuse("This template has no layout that can start a book.")
            }
            await editing.editSheets(operations, label: label, basedOn: shown, ifStale: .applyIfEmpty)
        }
    }

    /// Each names the spread by its id and means the same whatever else has changed: a spread that is gone by then is refused by the command.
    private func change(_ command: SpreadCommand, _ id: String) {
        guard id != coverID.text else { return QuietChecks.beep() }
        let spread = ExactString(id), shown = shownSheets?.revision
        // What is typed for the spread goes with its copy.
        inspector.commitPending()
        let standIn = command == .swapPages ? showSwapped(id) : nil
        begin { [self] in
            switch command {
            case .newSpread:
                guard let operation = try? await editing.queue.newSpread(behind: spread) else { return editing.refuse("No layout of this book fits after this spread.") }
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
        let spreads = ids.map { ExactString($0) }, shown = shownSheets?.revision, count = "\(ids.count) spreads "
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
                if let ids = sidebar.state?.ids, ids.indices.contains(requested) { sheetToSelect = ids[requested] }
                if await editing.edit([.moveSpreads(spreads, to: direction)], label: count + "moved", basedOn: shown, ifStale: .apply) { return }
                sheetToSelect = nil
            }
        }
    }
    private func move(_ sheet: String, to target: Int, _ state: SidebarState) {
        let others = state.ids.filter { $0 != sheet }
        guard target == 0 || others.indices.contains(target - 1) else { return sidebar.sync() }
        move(sheet, after: target > 0 ? others[target - 1] : nil, state)
    }
    private func move(_ id: String, after previous: String?, _ state: SidebarState) {
        guard previous != state.ids.firstIndex(of: id).flatMap({ $0 > 0 ? state.ids[$0 - 1] : nil }) else { return sidebar.sync() }
        guard id != coverID.text, !(previous == nil && state.ids.first == coverID.text) else { return refuseUnsupported() }
        sheetToSelect = id
        let shown = shownSheets?.revision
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
    func switchLayout(of sheet: String, page: String?, to definition: String, shown: PanelAnswer<LayoutsState>?, ifStale: EditRequest.StaleRule) {
        begin { [self] in
            var answer = shown
            // Read anew, the choices are of the book with what the page still had to enter. The user has been told if that failed.
            if answer == nil, await editing.settlePages() != nil { return }
            if answer == nil { answer = try? await panels.layouts(of: sheet, page: page.flatMap(PageSide.init)) }
            guard let answer else { return refuseUnsupported() }
            let state = answer.state
            var choice = state.choices.first { $0.id == definition }.map { (label: $0.label, span: $0.span) }
            // Another variant of the family that has a tile.
            if choice == nil { choice = await panels.layout(definition) }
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

    /// Enters what is being typed, as an export and the Book check need. Otherwise says why not, which the user has been told.
    /// A job that nobody asked for leaves the page alone: the user may have opened an editor there a moment ago, which would close under their hands.
    func settleForJob(isAskedFor: Bool = true) async -> String? { await settle(endsPage: isAskedFor) }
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
