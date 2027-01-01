import AppKit
import CryptoKit
import ImageFlowAppSupport
import ImageFlowBookPages
import ImageFlowConcurrency
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowUI
import Observation

/// What `PreviewPipeline` has its window do.
@MainActor
protocol PreviewHost: AnyObject {
    /// Shows these in the canvas and the sidebar, in place of all that were there.
    func showItems(_ items: [SheetItem])
    /// Sheets have other previews, or one that is out of date: the sidebar shows it.
    func previewsChanged()
    /// Whether the sidebar shows this sheet, or nearly.
    func isNearInSidebar(_ index: Int) -> Bool
    func show(tiles: [String: CGImage], for key: String)
    func report(_ message: String)
    /// A pass or a batch of tiles has begun or ended.
    func previewWorkChanged()
}

/// Draws the pictures of a window's sheets that are not live: the previews of the canvas and the sidebar, one pass at a time, the files they are in,
/// and the tiles of the layout picker. The window says when, and hands over the pictures it takes of the live sheet.
@MainActor @Observable
final class PreviewPipeline {
    private unowned let host: any PreviewHost
    /// The live editor, which goes first: nothing is drawn while it opens or leaves a sheet.
    @ObservationIgnored weak var editor: EditorBridge!
    /// What the window shows of the book. The pipeline keeps in it what there is of each preview.
    private let workspace: BookWorkspace
    private let engine: EditorEngine
    private let editing: BookEditing
    private let bookWindow: NSWindow
    private let canvas: CanvasScrollView
    /// The window's own, where the canvas reads the previews from.
    private let directory: URL
    private let previewCache: PreviewCache
    /// Serial off-main writer for this window's preview files and immediate cache hard-links.
    private let previewWriter = PreviewFileWriter()
    /// Whose write of each preview file came last, assigned synchronously on the main actor in the FIFO order of `previewWriter`.
    private var writes = PreviewWrites()
    /// What a pass or a batch of tiles waits for has changed: the editor, the view, a pass.
    private let changes = StateChanges()

    private(set) var previewTask: Task<Void, Never>? { didSet { changes.note(); host.previewWorkChanged() } }
    /// The pass that runs, as long as it takes sheets whose pictures are still to be drawn.
    private(set) var previewPass: PreviewPass?
    /// Preview passes are serialized by generation: only the newest pass may clear `previewTask` when it ends,
    /// so a cancelled pass cannot wipe the reference of one that has already replaced it.
    private var previewGeneration = 0
    /// The book was drawn again while the pass that shows the first sheet was drawing it. That sheet is shown all the
    /// same, and `BookWorkspace.previewURLs` are newer than the pass has.
    var changedBeforeShown = false

    /// The layout picker's batch render, one at a time: the newest state supersedes any running one. The
    /// generation numbers them, so a cancelled batch cannot clear the reference of its replacement.
    private var layoutRenderTask: Task<Void, Never>?
    private var layoutRenderGeneration = 0
    /// The preview key whose batch `layoutRenderTask` is rendering; nil when none is in flight.
    private(set) var renderingLayoutKey: String? { didSet { host.previewWorkChanged() } }
    /// Times the picker's tiles from the last choice of a sheet.
    var tileClock: TileClock?
    /// The picker's own preview renderer, created on demand and shared by every batch; closed on shutdown.
    private var layoutPreviewRenderer: PreviewRenderer?
    /// Whether the tiles of the sheet on show are being drawn for the first time: the previews of other sheets wait for that.
    private var layoutPreviewBusy = false { didSet { changes.note() } }
    /// The picker's tiles render at most this many pixels along their longest edge (still >= 2x Retina at max inspector width).
    private static let layoutTilePixelWidth = 320

    /// What makes the previews sharp that are zoomed in on.
    private let details: SheetDetailDrawer

    init(host: any PreviewHost, workspace: BookWorkspace, engine: EditorEngine, editing: BookEditing, bookWindow: NSWindow, canvas: CanvasScrollView, directory: URL) {
        (self.host, self.workspace, self.engine, self.editing) = (host, workspace, engine, editing)
        (self.bookWindow, self.canvas, self.directory) = (bookWindow, canvas, directory)
        details = SheetDetailDrawer(workspace: workspace, document: canvas.document) { engine.makePreviewRenderer(window: bookWindow, source: editing.pages) }
        previewCache = PreviewCache(engine: engine.name)
        details.pipeline = self
    }

    // MARK: - What is to be drawn

    /// The changes that are not drawn yet, by the number of the book they led to. nil: of all sheets.
    private var undrawn: [(number: Int, sheets: Set<String>?)] = []
    private var due: DispatchWorkItem?

    /// The book was changed, and no drawing has that yet.
    var hasChangesToDraw: Bool { !undrawn.isEmpty }
    func bookChanged(_ number: Int, _ sheets: Set<String>?) {
        undrawn.append((number, sheets))
        workspace.markDirty(sheets)
    }
    /// A drawing has the book with the changes up to this number. Which sheets look different in it: `redraw`, and those that the changes were about. nil: all.
    func bookDrawn(_ number: Int, redraw: Set<String>?) -> Set<String>? {
        var dirty = redraw
        for change in undrawn where change.number <= number { dirty = change.sheets.flatMap { dirty?.union($0) } }
        undrawn.removeAll { $0.number <= number }
        return dirty
    }

    /// Draws the sheets that are out of date once edits pause: a slider makes many.
    func drawOutdatedSoon() {
        due?.cancel()
        let next = DispatchWorkItem { [weak self] in self?.drawOutdated() }
        due = next
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: next)
    }
    /// Draws the sheets that are out of date or have no preview, from the book as it is now.
    func drawOutdated() {
        let previews = workspace.sheetIDs.map(workspace.preview(of:)), shown = canvas.document.sheets
        guard !editor.coordinator.isClosing, previews.count == shown.count else { return }
        let dirty = Set(previews.indices.filter { !previews[$0].url.isEmpty && (previews[$0].isDirty || !shown[$0].isReadable) })
        if !dirty.isEmpty { beginPreviewPass(previews.map(\.url), first: min(editor.requested, previews.count - 1), refreshing: dirty) }
    }

    /// The window tells of whatever is waited for here: what the editor does and which sheet is asked for, the edit bar, and what the canvas shows.
    func windowChanged() {
        changes.note()
        details.update()
    }

    /// The window goes. Whatever runs ends soon, and nothing waits for it.
    func end() {
        due?.cancel()
        previewTask?.cancel()
        details.end()
        closeLayoutPreviewRenderer()
    }

    // MARK: - Preview files

    /// Where the canvas reads a sheet's preview. Named after the spread, so a reorder keeps each file with its spread.
    func previewFile(_ index: Int) -> URL {
        if let sheet = workspace.sheet(at: index) {
            let name = SHA256.hash(data: Data(sheet.utf8)).map { String(format: "%02x", $0) }.joined()
            return directory.appendingPathComponent("spread-\(name).png")
        }
        return directory.appendingPathComponent(String(format: "sheet-%03d.png", index + 1))
    }

    /// Decodes a replacement preview for the sidebar and canvas before it is installed, so neither shows a
    /// placeholder for a frame. Off-screen sidebar rows skip eager decoding and decode lazily when scrolled into view.
    private func prepareReplacement(_ item: SheetItem, at index: Int) async {
        if host.isNearInSidebar(index) {
            await SidebarThumbnailStore.shared.prepare(item)
        }
        let document = canvas.document
        guard document.sheetFrames.indices.contains(index), document.sheetFrames[index].intersects(document.visibleRect) else { return }
        let pixels = document.sheetFrames[index].width * bookWindow.backingScaleFactor * canvas.magnification
        await SheetImageCache.shared.prepareReplacement(item, pixelWidth: pixels)
    }

    /// Shows the preview in the sheet's place. A sheet that had none yet stands there like the others of the book: the cover has other proportions, and so has
    /// every sheet after a change of the format. The canvas is laid out anew then, and what is in the middle of the view stays there.
    private func put(_ item: SheetItem, at index: Int) {
        let document = canvas.document, frame = document.sheetFrames.indices.contains(index) ? document.sheetFrames[index] : .zero
        document.sheets[index] = item
        // Not for the fraction of a pixel by which two pictures of a sheet can differ.
        if frame.height > 0, abs(frame.width / frame.height / item.aspectRatio - 1) > 0.002 { canvas.updateDocumentLayout(preservingViewport: true) }
    }

    /// Shows a capture of the sheet that leaves the editor as its preview, unless a preview that was written since is newer.
    func install(_ live: SheetPreview, places: SheetPlaces?, at index: Int) async throws {
        let file = previewFile(index)
        let token = writes.begin(file, by: .capture)
        let item = try await previewWriter.write(live.png, places: places, to: file)
        try checkOpen()
        guard writes.isLatest(token) else { return }
        await prepareReplacement(item, at: index)
        try checkOpen()
        guard writes.isLatest(token) else { return }
        put(item, at: index)
        workspace.setLacksPictures(live.pictures != .drawn, at: index)
        if live.pictures != .drawing { workspace.setDirty(false, at: index) }
        host.previewsChanged()
        canvas.document.displayIfNeeded()
        details.update()
    }

    private func checkOpen() throws {
        try Task.checkCancellation()
        if editor.coordinator.isClosing { throw CancellationError() }
    }

    /// Cache-link descriptor for a preview whose pictures are all drawn, so `previewWriter` links the exact file it
    /// just wrote before any later capture can overwrite that path.
    private func cacheLink(for preview: SheetPreview, at index: Int, url: String, in pass: PreviewPass) -> PreviewFileWriter.CacheLink? {
        guard let identity = pass.identity, preview.pictures == .drawn else { return nil }
        return PreviewFileWriter.CacheLink(cache: previewCache, index: index, spread: RenderURL.spread(url), identity: identity)
    }

    /// Keeps a capture for the next launch, under the new content revision. Fire-and-forget on purpose: the
    /// reading of the book, the 2400-pixel resize and the disk write run on a background task of their own, off the
    /// main actor, so they never block the sheet handoff that goes on without it.
    func storeInCache(_ png: Data, places: SheetPlaces?, index: Int, previewURL: String) {
        let cache = previewCache
        guard let drawn = book(of: previewURL) else { return }
        Task(priority: .utility) {
            await offMain(priority: .utility) {
                let identity = cache.identity(of: drawn)
                guard let canonical = try? PreviewImage.png(png, pixelWidth: PreviewCache.width) else { return }
                cache.store(canonical, places: places, index: index, spread: RenderURL.spread(previewURL), identity: identity)
            }
        }
    }

    /// The book that a preview is of; nil when nobody has it.
    private func book(of previewURL: String) -> PageBook? { RenderURL.revision(previewURL).flatMap(editing.pages.server.book) }

    // MARK: - Preview passes

    /// Starts a preview pass, cancelling and superseding any running one. The pass is numbered: when it ends
    /// it may clear `previewTask` only if no newer pass has replaced it, so a cancelled startup pass cannot
    /// wipe the reference of a sidebar refresh that already took over.
    func beginPreviewPass(_ urls: [String], first: Int, refreshing: Set<Int>? = nil) {
        previewGeneration += 1
        if canvas.document.sheets.isEmpty { changedBeforeShown = false }
        let token = previewGeneration
        let previous = previewTask
        previous?.cancel()
        previewPass = nil
        previewTask = Task { @MainActor [weak self, weak host] in
            await previous?.value
            guard let self, let host else { return }
            // The pass asks the window for something after every sheet.
            defer { withExtendedLifetime(host) {} }
            defer { if token == self.previewGeneration { self.previewTask = nil } }
            guard !Task.isCancelled else { return }
            do {
                try await self.generatePreviews(urls, first: first, refreshing: refreshing)
            } catch is CancellationError {
            } catch where self.changedBeforeShown && !Task.isCancelled {
                // The book was loaded again meanwhile, and may draw now.
                self.beginPreviewPass(self.workspace.previewURLs, first: self.editor.requested)
            } catch {
                let label = refreshing == nil ? "Previews failed" : "Preview refresh failed"
                host.report("\(label): \(error.localizedDescription)")
            }
        }
    }

    /// Renders the previews of `urls`, independent of the live editor. Visible sheets go first, then the selected one, then
    /// outwards. The first pass shows cached previews from an earlier launch at once; `refreshing` renders only those
    /// sheets again (after a sidebar edit).
    ///
    /// A sheet whose template still draws pictures (`<RenderedImage>`: a map from network tiles takes seconds) does not
    /// hold the others up: it is shown without them, and rendered again, waiting for them, in a second page beside the
    /// first (`drawPictures`). Only one with all its pictures is kept for the next launch.
    private func generatePreviews(_ urls: [String], first: Int, refreshing: Set<Int>? = nil) async throws {
        // A sidebar edit that finishes while the window is closing must not start another preview pass.
        guard !editor.coordinator.isClosing else { throw CancellationError() }
        guard urls.indices.contains(first), case let source = editing.pages else {
            throw EditorError("The book has no previews.")
        }
        let pass = PreviewPass(urls: urls, isRefresh: refreshing != nil, changes: changes)
        let cache = previewCache, drawn = book(of: urls[first])
        let urgency: TaskPriority = refreshing == nil ? .userInitiated : .utility
        let identity = Task(priority: urgency) { await offMain(priority: urgency) { drawn.map(cache.identity) } }
        if let refreshing {
            pass.completed = Set(urls.indices).subtracting(refreshing)
        } else {
            pass.identity = await identity.value
            try Task.checkCancellation()
            // Nothing is drawn yet: from the start, with the book as it is now.
            if changedBeforeShown {
                beginPreviewPass(workspace.previewURLs, first: editor.requested)
                throw CancellationError()
            }
            pass.completed = await loadCached(urls, first: first, identity: pass.identity)
        }
        try Task.checkCancellation()
        previewPass = pass
        defer { if previewPass === pass { previewPass = nil } }
        if pass.completed.count == urls.count {
            LaunchClock.note("previews")
            fputs("Preview pass finished: \(urls.count) sheets, all cached\n", stderr)
            return
        }
        let newRenderer: @MainActor @Sendable () -> PreviewRenderer = { [engine, bookWindow] in
            engine.makePreviewRenderer(window: bookWindow, source: source)
        }
        let renderer = newRenderer()
        do {
            if canvas.document.sheets.isEmpty { try await drawFirst(first, pass, renderer) }
            // Leaving the group on an error cancels the others and waits for their pages to close.
            try await withThrowingTaskGroup(of: Void.self) { group in
                pass.pagesDrawing = PreviewPass.sheetPages
                for number in 0..<PreviewPass.sheetPages {
                    let page = number == 0 ? renderer : nil
                    group.addTask { try await self.drawSheets(pass, on: page, or: newRenderer) }
                }
                for _ in 0..<PreviewPass.picturePages { group.addTask { try await self.drawPictures(pass, newRenderer) } }
                try await group.waitForAll()
            }
            LaunchClock.note("previews")
            keepPreviews(pass, identity)
            fputs("Preview pass finished: \(urls.count) sheets, \(pass.failures) failures in \(pass.milliseconds) ms\n", stderr)
        } catch {
            // The renderer must finish closing before this pass ends, on the failing path too, so nothing the
            // shutdown waits on can complete while a renderer is still open.
            await renderer.close()
            throw error
        }
    }

    /// The first preview fixes the layout: every sheet of a book has the same format.
    private func drawFirst(_ first: Int, _ pass: PreviewPass, _ renderer: PreviewRenderer) async throws {
        let urls = pass.urls
        let preview = try await renderer.sheet(url: urls[first], pixelWidth: PreviewCache.width, waitForPictures: false)
        try Task.checkCancellation()
        let file = previewFile(first)
        let link = cacheLink(for: preview, at: first, url: urls[first], in: pass)
        _ = writes.begin(file, by: .pass)
        let item = try await previewWriter.write(preview.png, places: preview.places, to: file, cacheLink: link)
        try Task.checkCancellation()
        guard item.isReadable else { throw EditorError("The first preview is unreadable.") }
        if preview.pictures == .drawing { pass.incomplete.insert(first) }
        let changed = changedBeforeShown
        changedBeforeShown = false
        if !changed { show(addresses: urls, first) }
        host.showItems(urls.indices.map { $0 == first ? item : SheetItem(url: previewFile($0), placeholderSize: item.pixelSize) })
        workspace.setLacksPictures(preview.pictures != .drawn, at: first)
        LaunchClock.note("first preview")
        fputs("First preview: sheet \(first + 1) in \(pass.milliseconds) ms (\(preview.times))\n", stderr)
        editor.select(first)
        pass.completed.insert(first)
        // Without the pictures that its template draws it is owed another one, by a pass that replaces this one too.
        if pass.incomplete.contains(first) { workspace.setDirty(true, at: first) } else if !changed { workspace.setDirty(false, at: first) }
        host.previewsChanged()
        // The other sheets are drawn as the book is now, by a pass that replaces this one, as is this one if it looks different.
        if changed { drawOutdated() }
    }

    /// Draws sheets on `page`, or on one of its own, which is closed at the end.
    private func drawSheets(_ pass: PreviewPass, on page: PreviewRenderer?, or newRenderer: @MainActor @Sendable () -> PreviewRenderer) async throws {
        let page = if let page { page } else { newRenderer() }
        do { try await drawSheets(pass, page) } catch {
            await page.close()
            throw error
        }
        await page.close()
    }
    /// Every sheet once, one at a time in each page that does this.
    private func drawSheets(_ pass: PreviewPass, _ renderer: PreviewRenderer) async throws {
        while pass.completed.count < pass.urls.count {
            // Yield to the editor during a handoff and to the layout picker's tiles, and re-read the viewport after every capture.
            while editor.pending != nil || layoutPreviewBusy { try await changes.next() }
            try Task.checkCancellation()
            let document = canvas.document
            let lacking = Set(document.sheets.indices.filter { !document.sheets[$0].isReadable })
            guard let index = nextPreviewIndex(excluding: pass.completed, selected: editor.requested,
                                               frames: document.sheetFrames, visible: document.visibleRect, lacking: lacking) else { break }
            pass.current.insert(index)
            defer { pass.current.remove(index) }
            pass.completed.insert(index)
            guard isCurrent(index, pass), needsPreview(index, pass) else { continue }
            do {
                let preview = try await renderer.sheet(url: pass.urls[index], pixelWidth: PreviewCache.width, waitForPictures: false)
                try Task.checkCancellation()
                // A save can land while the old revision renders.
                guard isCurrent(index, pass), needsPreview(index, pass) else { continue }
                if preview.pictures == .drawing {
                    pass.incomplete.insert(index)
                    workspace.setDirty(true, at: index)
                    // The preview it has shows its pictures as they were: better than none until the next is done.
                    if document.sheets[index].isReadable { continue }
                }
                try await show(preview, at: index, pass, owesPictures: preview.pictures == .drawing)
                fputs("Preview: sheet \(index + 1) at \(pass.milliseconds) ms (\(preview.times))\n", stderr)
            } catch { try failed(index, error, pass) }
        }
        pass.pagesDrawing -= 1
    }

    /// A sheet may have left the editor meanwhile, and its picture is its preview then.
    private func needsPreview(_ index: Int, _ pass: PreviewPass) -> Bool {
        pass.isRefresh || !canvas.document.sheets[index].isReadable || workspace.isDirty(at: index)
    }

    /// Whether the window still shows the sheet as `pass` draws it. Spreads can come and go while a sheet is drawn, before another pass replaces this one.
    private func isCurrent(_ index: Int, _ pass: PreviewPass) -> Bool {
        pass.urls.indices.contains(index) && canvas.document.sheets.indices.contains(index) && workspace.previewURL(at: index) == pass.urls[index]
    }

    /// The sheets that were still drawing their pictures, once these are done. They begin when every visible sheet has a
    /// preview, so they hold up none of those, and run beside the sheets out of view: visible ones first here too.
    private func drawPictures(_ pass: PreviewPass, _ newRenderer: @MainActor () -> PreviewRenderer) async throws {
        var renderer: PreviewRenderer?
        do {
            while true {
                while editor.pending != nil || pass.lacksVisible(canvas.document) { try await changes.next() }
                try Task.checkCancellation()
                let document = canvas.document
                guard let index = nextPreviewIndex(excluding: Set(0..<max(pass.urls.count, document.sheets.count)).subtracting(pass.incomplete), selected: editor.requested,
                                                   frames: document.sheetFrames, visible: document.visibleRect) else {
                    // One that is being drawn may have to give way, and is taken up again then.
                    if pass.isDrawn, pass.picturing == 0 {
                        if previewPass === pass { previewPass = nil }
                        break
                    }
                    try await changes.next()
                    continue
                }
                pass.incomplete.remove(index)
                guard isCurrent(index, pass) else { continue }
                pass.picturing += 1
                defer { pass.picturing -= 1 }
                if renderer == nil { renderer = newRenderer() }
                guard let page = renderer else { break }
                // A picture can take a minute. A page that is closed answers at once, so one that waits for a sheet nobody
                // looks at any more gives way to one that is looked at, and to the end of the pass.
                var gaveWay = false
                let watch = Task { @MainActor [changes] in
                    // Not for one that is only scrolled past: another page takes its time to load.
                    repeat {
                        while !pass.isEclipsed(index, document) { try await changes.next() }
                        try await Task.sleep(for: .milliseconds(100))
                    } while !pass.isEclipsed(index, document)
                    gaveWay = true
                    await page.close()
                }
                defer { watch.cancel() }
                do {
                    let preview = try await withTaskCancellationHandler {
                        try await page.sheet(url: pass.urls[index], pixelWidth: PreviewCache.width, waitForPictures: true)
                    } onCancel: { Task { @MainActor in await page.close() } }
                    watch.cancel()
                    if gaveWay { renderer = nil }
                    try Task.checkCancellation()
                    guard isCurrent(index, pass) else { continue }
                    try await show(preview, at: index, pass, owesPictures: false)
                    fputs("Preview: sheet \(index + 1) with its pictures at \(pass.milliseconds) ms (\(preview.times))\n", stderr)
                } catch {
                    if gaveWay, !Task.isCancelled {
                        renderer = nil
                        pass.incomplete.insert(index)
                    } else { try failed(index, error, pass) }
                }
            }
        } catch {
            await renderer?.close()
            throw error
        }
        await renderer?.close()
    }

    /// The sheet left the editor before its pictures were there, so what is shown of it lacks them: the pass that runs draws them with
    /// those of the other sheets, or a new one if it has an older book or has none left to draw.
    func drawOwedPictures(_ index: Int) {
        // The sheets an edit changed are drawn once the window has the book with it (`show`).
        guard !hasChangesToDraw else { return }
        if let pass = previewPass, isCurrent(index, pass) {
            // A pass that has yet to come to the sheet finds out by itself, unless it has a preview by then.
            pass.incomplete.insert(index)
        } else { drawOutdated() }
    }

    /// `owesPictures`: the template still draws some, and a page that waits for them may have taken the sheet out of `incomplete` already.
    private func show(_ preview: SheetPreview, at index: Int, _ pass: PreviewPass, owesPictures: Bool) async throws {
        let file = previewFile(index)
        let link = cacheLink(for: preview, at: index, url: pass.urls[index], in: pass)
        // Before the await, so that a capture of the sheet, or its next preview, that begins while this one is written and decoded is the later one.
        // The other pages of the pass write other files meanwhile, which says nothing of this one.
        let token = writes.begin(file, by: .pass)
        let item = try await previewWriter.write(preview.png, places: preview.places, to: file, cacheLink: link)
        try Task.checkCancellation()
        guard isCurrent(index, pass), isInstallable(token) else { return }
        await prepareReplacement(item, at: index)
        try Task.checkCancellation()
        guard isCurrent(index, pass), isInstallable(token) else { return }
        put(item, at: index)
        workspace.setLacksPictures(preview.pictures != .drawn, at: index)
        workspace.setDirty(owesPictures || pass.incomplete.contains(index), at: index)
        host.previewsChanged()
        // A format changed outside the app resizes the sheet under the live editor.
        if index == editor.active { editor.placeBrowser() }
        details.update()
    }

    /// Whether nothing has replaced the file since. A capture that did says itself what the sheet is owed.
    private func isInstallable(_ token: PreviewWrites.Token) -> Bool {
        if writes.isLatest(token) { return true }
        if writes.isCaptured(token.file) { host.previewsChanged() }
        return false
    }

    /// Everything is drawn: what the window shows of each sheet is how it looks in the book of the pass, also of those the pass had no need to draw, for they look the
    /// same in it. So the next launch shows them all, whichever edit came last.
    private func keepPreviews(_ pass: PreviewPass, _ identity: Task<PreviewCache.Identity?, Never>) {
        let states = workspace.sheetIDs.map(workspace.preview(of:)), shown = canvas.document.sheets
        guard !hasChangesToDraw, states.map(\.url) == pass.urls, states.count == shown.count else { return }
        let cache = previewCache
        let held = cache.hold(states.indices.filter { shown[$0].isReadable && !states[$0].isDirty && !states[$0].lacksPictures }
            .map { ($0, RenderURL.spread(pass.urls[$0]), previewFile($0)) })
        Task(priority: .utility) {
            let identity = await identity.value
            await offMain(priority: .utility) { cache.keep(held, identity: identity) }
        }
    }

    /// The sheets are those of a drawing of the book, which has them at these addresses.
    private func show(addresses urls: [String], _ first: Int) {
        workspace.show(previews: Dictionary(zip(workspace.sheetIDs, urls), uniquingKeysWith: { first, _ in first }), of: RenderURL.revision(urls[first]))
    }

    private func failed(_ index: Int, _ error: Error, _ pass: PreviewPass) throws {
        try Task.checkCancellation()
        pass.failures += 1
        fputs("Preview failed for sheet \(index + 1): \(error.localizedDescription)\n", stderr)
    }

    /// Shows the cached previews of an earlier launch, with placeholders for the rest, and opens the first sheet. One of the book as it was before stands in for
    /// the sheet until the pass has drawn it. Returns the indices of those that are as they should be.
    private func loadCached(_ urls: [String], first: Int, identity: PreviewCache.Identity?) async -> Set<Int> {
        guard let identity else { return [] }
        let cache = previewCache
        let destinations = urls.indices.map { previewFile($0) }
        let formatRatio: CGFloat? = workspace.shownSheets.flatMap { sheets in
            guard let width = sheets.info.sheetWidthMM, let height = sheets.info.sheetHeightMM, width > 0 else { return nil }
            return CGFloat(height / width)
        }
        let (cached, current, outdated): ([Int: SheetItem], Set<Int>, Set<Int>) = await offMain {
            let expected = urls.indices.map { cache.url(index: $0, spread: RenderURL.spread(urls[$0]), identity: identity) }
            let valid = Set(urls.indices.filter { cache.isValid(expected[$0]) })
            let older = cache.older(urls.indices.filter { !valid.contains($0) }.map { ($0, RenderURL.spread(urls[$0])) }, identity: identity)
            cache.prune(identity, keeping: expected + older.values)
            var found: [Int: SheetItem] = [:]
            for index in urls.indices {
                guard let file = valid.contains(index) ? expected[index] : older[index] else { continue }
                let destination = destinations[index]
                guard (try? PreviewCache.materialize(file, at: destination)) != nil else { continue }
                let item = SheetItem(url: destination)
                let matchesFormat = formatRatio.map { ratio in
                    item.pixelSize.width > 0 && abs(item.pixelSize.height / item.pixelSize.width - ratio) < 0.01
                } ?? false
                // One of another format is no picture of this book.
                if item.isReadable, valid.contains(index) || matchesFormat { found[index] = item }
            }
            let current = valid.intersection(found.keys), outdated = Set(found.keys).subtracting(current)
            return (found, current, outdated)
        }
        guard !Task.isCancelled, !editor.coordinator.isClosing else { return [] }
        LaunchClock.note("cached previews")
        fputs("Preview cache: \(current.count) of \(urls.count) sheets cached, \(outdated.count) as they were before\n", stderr)
        guard !cached.isEmpty else { return [] }
        let reference = cached[first] ?? cached.keys.sorted().compactMap { cached[$0] }.first
        let size = reference?.pixelSize ?? CGSize(width: PreviewCache.width, height: 1600)
        show(addresses: urls, first)
        host.showItems(urls.indices.map { cached[$0] ?? SheetItem(url: previewFile($0), placeholderSize: size) })
        workspace.markDirty(Set(outdated.compactMap(workspace.sheet(at:))))
        editor.select(first)
        return current
    }

    // MARK: - Layout picker

    /// Renders the layout previews of the sheet the picker shows: one batch page, every choice's tile. The
    /// newest state supersedes any batch still rendering; the decode runs off the main thread and its tiles
    /// paint without reloading the picker.
    ///
    /// The tiles of a sheet the user has just chosen come at once, before the previews of other sheets, and without the pictures that the
    /// template would have to draw for them (`<RenderedImage>`: a map from network tiles takes seconds). Once nothing else is
    /// going on, they are drawn again with these; by then the editor has mostly drawn the sheet's own.
    func renderLayoutPreviews(_ state: LayoutsState, sheet: Int) {
        layoutRenderGeneration += 1
        let token = layoutRenderGeneration
        let key = state.previewKey
        renderingLayoutKey = key
        // After an edit there is no choice of a sheet to count from.
        let isChosen = tileClock.map { !$0.isDone } ?? false
        if LayoutPreviewCache.shared.cached(for: key) == nil {
            if !isChosen { tileClock = TileClock(sheet: sheet) }
            tileClock?.mark("asked")
        }
        layoutRenderTask?.cancel()
        // The batch this one replaces holds the previews up no more: this one may itself wait for them.
        layoutPreviewBusy = false
        layoutRenderTask = Task { @MainActor [weak self, weak host] in
            guard let self, let host else { return }
            defer {
                if token == self.layoutRenderGeneration {
                    self.layoutRenderTask = nil
                    self.layoutPreviewBusy = false
                    self.renderingLayoutKey = nil
                }
                withExtendedLifetime(host) {}
            }
            do {
                let cache = LayoutPreviewCache.shared
                if cache.cached(for: key) == nil {
                    // Not after every key press.
                    if !isChosen { try await self.waitUntilQuiet(on: sheet, afterPreviews: false) }
                    try Task.checkCancellation()
                    self.layoutPreviewBusy = true
                    self.tileClock?.mark("begun")
                    try await self.drawLayoutPreviews(state, waitForPictures: false)
                    self.layoutPreviewBusy = false
                }
                if cache.isOwed(key) {
                    try await self.waitUntilQuiet(on: sheet, afterPreviews: true)
                    try await self.drawLayoutPreviews(state, waitForPictures: true)
                }
            } catch {
                if !(error is CancellationError) && !Task.isCancelled && !self.editor.coordinator.isClosing {
                    fputs("Layout previews failed: \(error.localizedDescription)\n", stderr)
                }
            }
        }
    }

    /// Draws one batch and shows it. A batch the picker has already moved past (the user switched sheets) is ignored there.
    private func drawLayoutPreviews(_ state: LayoutsState, waitForPictures: Bool) async throws {
        let batch = try await renderLayoutBatch(state.batchRenderURL, waitForPictures: waitForPictures)
        try Task.checkCancellation()
        tileClock?.mark("pictured")
        let images = LayoutPreviewCache.shared.storeImages(batch.images, for: state.previewKey, isOwed: batch.isOwed && !waitForPictures)
        host.show(tiles: images, for: state.previewKey)
        tileClock?.finish(cached: false, page: batch.times)
    }

    /// Returns when the book has settled on this sheet and nothing is being opened, saved or typed for a moment, so that drawing
    /// maps for the tiles never competes with a handoff or a key press (the same hold Electron's book view gives its previews).
    private func waitUntilQuiet(on sheet: Int, afterPreviews: Bool) async throws {
        var quietSince: TimeInterval?
        let settle: TimeInterval = !afterPreviews && layoutPreviewRenderer == nil ? 0.15 : 0.5
        while true {
            try checkOpen()
            guard editor.requested == sheet else { throw CancellationError() }
            guard editor.pending == nil, !(afterPreviews && previewTask != nil), editor.active == sheet, editor.editBarState.kind == .none else {
                quietSince = nil
                try await changes.next()
                continue
            }
            let now = ProcessInfo.processInfo.systemUptime, since = quietSince ?? now
            quietSince = since
            guard now - since < settle else { return }
            try await changes.next(within: settle - (now - since))
        }
    }

    /// One batch page through the picker's own preview renderer, created on demand and shared by every batch.
    /// A shutdown between creation and use closes the fresh renderer instead of leaking it.
    private func renderLayoutBatch(_ url: String, waitForPictures: Bool) async throws -> PreviewBatchResult {
        try Task.checkCancellation()
        guard !editor.coordinator.isClosing else { throw CancellationError() }
        if let renderer = layoutPreviewRenderer {
            return try await renderer.pngBatch(url: url, tilePixelWidth: Self.layoutTilePixelWidth, waitForPictures: waitForPictures)
        }
        let renderer = engine.makePreviewRenderer(window: bookWindow, source: editing.pages)
        if Task.isCancelled || editor.coordinator.isClosing {
            await renderer.close()
            throw CancellationError()
        }
        layoutPreviewRenderer = renderer
        // Picturing them takes the graphics process a tenth of a second, which the sheet that is being opened would wait for.
        renderer.beforePictured = { [weak editor, changes] in
            let end = ProcessInfo.processInfo.systemUptime + 0.4
            while let editor, editor.pending != nil || editor.active != editor.requested, case let left = end - ProcessInfo.processInfo.systemUptime, left > 0 {
                do { try await changes.next(within: left) } catch { return }
            }
        }
        return try await renderer.pngBatch(url: url, tilePixelWidth: Self.layoutTilePixelWidth, waitForPictures: waitForPictures)
    }

    /// Abandons the batch being drawn, if there is one. Its page stays for the next one: loading a page takes longer than what is left of a batch, and one
    /// that waits for maps is told to stop (`pngBatch`).
    func abandonLayoutPreviewBatch() {
        layoutRenderGeneration += 1
        layoutRenderTask?.cancel()
        layoutRenderTask = nil
        layoutPreviewBusy = false
        renderingLayoutKey = nil
    }

    /// Closes the picker's preview renderer, if it ever needed one. Fire-and-forget on purpose: both engines'
    /// renderers stop their in-flight work without waiting, so nothing the shutdown waits on can hang here.
    func closeLayoutPreviewRenderer() {
        abandonLayoutPreviewBatch()
        guard let renderer = layoutPreviewRenderer else { return }
        layoutPreviewRenderer = nil
        Task { @MainActor in await renderer.close() }
    }
}

/// What the pages of a preview pass share.
@MainActor
final class PreviewPass {
    let urls: [String]
    let isRefresh: Bool
    var identity: PreviewCache.Identity?
    /// The sheets that were rendered, or are being rendered, or need not be.
    var completed: Set<Int> = [] { didSet { changes.note() } }
    /// Those shown without the pictures their template draws, whose turn to be rendered with them has not come.
    var incomplete: Set<Int> = [] { didSet { changes.note() } }
    /// The sheets being rendered for the first time.
    var current: Set<Int> = [] { didSet { changes.note() } }
    /// How many pages still render sheets for the first time, and how many are waiting for a sheet's pictures.
    var pagesDrawing = 1 { didSet { changes.note() } }
    var picturing = 0 { didSet { changes.note() } }
    /// Every sheet was rendered once: `incomplete` gets no more.
    var isDrawn: Bool { pagesDrawing == 0 }
    /// How many pages draw at once. On a book of 43 sheets with 14 maps, on a Mac with 12 cores, one of each took 19 s, two of each 13 s, and three of each 12 s.
    static let sheetPages = 2, picturePages = 2
    var failures = 0
    /// The pages wait for each other, and look again when one of these changes.
    private let changes: StateChanges
    private let started = ProcessInfo.processInfo.systemUptime
    var milliseconds: Int { Int((ProcessInfo.processInfo.systemUptime - started) * 1000) }

    init(urls: [String], isRefresh: Bool, changes: StateChanges) { (self.urls, self.isRefresh, self.changes) = (urls, isRefresh, changes) }

    private func visible(_ document: SheetDocumentView) -> Set<Int> {
        Set(document.sheetFrames.indices.filter { document.sheetFrames[$0].intersects(document.visibleRect) })
    }
    /// Whether a visible sheet has not been rendered once.
    func lacksVisible(_ document: SheetDocumentView) -> Bool {
        !isDrawn && visible(document).contains { current.contains($0) || !completed.contains($0) }
    }
    /// Whether the pictures of a visible sheet wait for those of this one, which is out of view.
    func isEclipsed(_ index: Int, _ document: SheetDocumentView) -> Bool {
        let visible = visible(document)
        return !visible.contains(index) && !visible.isDisjoint(with: incomplete)
    }
}

/// Lets a task wait until something has changed, in place of looking every few milliseconds. Whoever waits looks at the state, and calls `next` when
/// it is not as wanted yet: both on the main actor with nothing in between, so no change is missed.
@MainActor
final class StateChanges {
    private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
    private var last = 0

    /// Those that wait look again, once whoever changes the state is done with it.
    func note() {
        guard !waiting.isEmpty else { return }
        let woken = waiting.values
        waiting = [:]
        for one in woken { one.resume() }
    }

    /// Returns after the next change, or when the time is up. Throws once the task is cancelled.
    func next(within limit: TimeInterval? = nil) async throws {
        try Task.checkCancellation()
        last += 1
        let id = last
        let timer = limit.map { limit in
            Task {
                try await Task.sleep(for: .seconds(limit))
                self.wake(id)
            }
        }
        defer { timer?.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiting[id] = $0 }
        } onCancel: {
            Task { @MainActor in self.wake(id) }
        }
        try Task.checkCancellation()
    }

    private func wake(_ id: Int) { waiting.removeValue(forKey: id)?.resume() }
}

/// Serializes all preview file writes and immediate cache hard-links for one window on a dedicated off-main FIFO
/// queue. Callers enqueue synchronously from the main actor before suspending, so write order on disk matches
/// main-actor state order and cache hard-links always capture the exact file written by that job.
final class PreviewFileWriter: Sendable {
    struct CacheLink: Sendable {
        let cache: PreviewCache
        let index: Int
        let spread: String?
        let identity: PreviewCache.Identity
    }

    private struct Job: Sendable {
        let png: Data
        let places: SheetPlaces?
        let file: URL
        let cacheLink: CacheLink?
    }

    private let queue = DispatchQueue(label: "ch.wirhabenzeit.imageflow.preview-writer", qos: .userInitiated)

    func write(_ png: Data, places: SheetPlaces?, to file: URL, cacheLink: CacheLink? = nil) async throws -> SheetItem {
        let job = Job(png: png, places: places, file: file, cacheLink: cacheLink)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    try job.png.write(to: job.file, options: .atomic)
                    job.places?.keep(with: job.file)
                    if let link = job.cacheLink {
                        link.cache.linkOrStore(from: job.file, png: job.png, places: job.places,
                                               index: link.index, spread: link.spread, identity: link.identity)
                    }
                    let item: SheetItem
                    if let size = PreviewImage.pngDimensions(job.png) {
                        item = SheetItem(url: job.file, pixelSize: size)
                    } else {
                        item = SheetItem(url: job.file)
                    }
                    continuation.resume(returning: item)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
