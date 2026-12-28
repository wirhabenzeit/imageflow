import AppKit
import CryptoKit
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPageChannel

extension BookWindowController {
    /// Where the canvas reads a sheet's preview. Named after the spread, so a reorder keeps each file with its spread.
    func previewFile(_ index: Int) -> URL {
        if let ids = sidebar.state?.ids, ids.indices.contains(index) {
            let name = SHA256.hash(data: Data(ids[index].utf8)).map { String(format: "%02x", $0) }.joined()
            return directory.appendingPathComponent("spread-\(name).png")
        }
        return directory.appendingPathComponent(String(format: "sheet-%03d.png", index + 1))
    }

    /// Decodes a replacement preview for the sidebar and canvas before it is installed, so neither shows a
    /// placeholder for a frame. Off-screen sidebar rows skip eager decoding and decode lazily when scrolled into view.
    func prepareReplacement(_ item: SheetItem, at index: Int) async {
        if sidebar.list.needsPreparedThumbnail(at: index) {
            await SidebarThumbnailStore.shared.prepare(item)
        }
        let document = canvas.document
        guard document.sheetFrames.indices.contains(index), document.sheetFrames[index].intersects(document.visibleRect) else { return }
        let pixels = document.sheetFrames[index].width * bookWindow.backingScaleFactor * canvas.magnification
        await SheetImageCache.shared.prepareReplacement(item, pixelWidth: pixels)
    }

    /// Claims the next monotonic write token for `file` synchronously on the main actor, matching the FIFO submission
    /// order of `previewWriter`.
    func beginPreviewWrite(for file: URL) -> Int {
        let next = (previewWriteTokens[file] ?? 0) + 1
        previewWriteTokens[file] = next
        return next
    }

    func isLatestPreviewWrite(_ token: Int, for file: URL) -> Bool {
        previewWriteTokens[file] == token
    }

    /// Cache-link descriptor for a preview whose pictures are all drawn, so `previewWriter` links the exact file it
    /// just wrote before any later capture can overwrite that path.
    private func cacheLink(for preview: SheetPreview, at index: Int, url: String, in pass: PreviewPass) -> PreviewFileWriter.CacheLink? {
        guard let identity = pass.identity, preview.pictures == .drawn else { return nil }
        return PreviewFileWriter.CacheLink(cache: previewCache, index: index, spread: RenderURL.spread(url), identity: identity)
    }

    /// Keeps a capture for the next launch, under the new content revision. Fire-and-forget on purpose: the
    /// summary POST, the 2400-pixel resize and the disk write run on a background task of their own, off the
    /// main actor, so they never block the sheet handoff that goes on without it.
    func storeInCache(_ png: Data, places: SheetPlaces?, index: Int, previewURL: String) {
        let cache = previewCache
        guard let summary = summary(of: previewURL) else { return }
        Task.detached(priority: .utility) {
            guard let identity = await cache.identity(summary),
                  let canonical = try? PreviewImage.png(png, pixelWidth: PreviewCache.width) else { return }
            cache.store(canonical, places: places, index: index, spread: RenderURL.spread(previewURL), identity: identity)
        }
    }

    /// Reads what is known of the book that a preview is of; nil when nobody has it.
    private func summary(of previewURL: String) -> (@Sendable () async throws -> [String: Any])? {
        guard let book = RenderURL.revision(previewURL).flatMap(editing.pages.server.book) else { return nil }
        return { try JSONSerialization.jsonObject(with: book.summary) as? [String: Any] ?? [:] }
    }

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
        previewTask = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            defer { if token == self.previewGeneration { self.previewTask = nil } }
            guard !Task.isCancelled else { return }
            do {
                try await self.generatePreviews(urls, first: first, refreshing: refreshing)
            } catch is CancellationError {
            } catch where self.changedBeforeShown && !Task.isCancelled {
                // The book was loaded again meanwhile, and may draw now.
                self.beginPreviewPass(self.previewURLs, first: self.requested)
            } catch {
                let label = refreshing == nil ? "Previews failed" : "Preview refresh failed"
                self.report("\(label): \(error.localizedDescription)")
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
    func generatePreviews(_ urls: [String], first: Int, refreshing: Set<Int>? = nil) async throws {
        // A sidebar edit that finishes while the window is closing must not start another preview pass.
        guard !coordinator.isClosing else { throw CancellationError() }
        guard urls.indices.contains(first), case let source = editing.pages else {
            throw EditorError("The book has no previews.")
        }
        let pass = PreviewPass(urls: urls, isRefresh: refreshing != nil)
        let cache = previewCache, summary = summary(of: urls[first])
        let identity = Task.detached(priority: refreshing == nil ? .userInitiated : .utility) { () -> PreviewCache.Identity? in
            guard let summary else { return nil }
            return await cache.identity(summary)
        }
        if let refreshing {
            pass.completed = Set(urls.indices).subtracting(refreshing)
        } else {
            pass.identity = await identity.value
            try Task.checkCancellation()
            // Nothing is drawn yet: from the start, with the book as it is now.
            if changedBeforeShown {
                beginPreviewPass(previewURLs, first: requested)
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
        let newRenderer: @MainActor @Sendable () async throws -> PreviewRenderer = { [engine, bookWindow] in
            try await engine.makePreviewRenderer(window: bookWindow, source: source)
        }
        let renderer = try await newRenderer()
        do {
            if canvas.document.sheets.isEmpty { try await drawFirst(first, pass, renderer) }
            // Leaving the group on an error cancels the others and waits for their pages to close.
            try await withThrowingTaskGroup(of: Void.self) { group in
                pass.pagesDrawing = PreviewPass.sheetPages
                for number in 0..<PreviewPass.sheetPages {
                    group.addTask { @MainActor in
                        let page = number == 0 ? renderer : try await newRenderer()
                        do { try await self.drawSheets(pass, page) } catch {
                            await page.close()
                            throw error
                        }
                        await page.close()
                    }
                }
                for _ in 0..<PreviewPass.picturePages { group.addTask { @MainActor in try await self.drawPictures(pass, newRenderer) } }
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
        _ = beginPreviewWrite(for: file)
        let item = try await previewWriter.write(preview.png, places: preview.places, to: file, cacheLink: link)
        try Task.checkCancellation()
        guard item.isReadable else { throw EditorError("The first preview is unreadable.") }
        if preview.pictures == .drawing { pass.incomplete.insert(first) }
        let changed = changedBeforeShown
        changedBeforeShown = false
        if !changed {
            previewURLs = urls
            currentRevision = RenderURL.revision(urls[first])
        }
        showItems(urls.indices.map { $0 == first ? item : SheetItem(url: previewFile($0), placeholderSize: item.pixelSize) })
        note(preview.pictures, of: first)
        LaunchClock.note("first preview")
        fputs("First preview: sheet \(first + 1) in \(pass.milliseconds) ms (\(preview.times))\n", stderr)
        select(first)
        pass.completed.insert(first)
        if pass.incomplete.contains(first) { sidebar.previewOwed(first) } else if !changed { sidebar.previewReady(first) }
        // The other sheets are drawn as the book is now, by a pass that replaces this one, as is this one if it looks different.
        if changed { drawOutdatedPreviews() }
    }

    /// Every sheet once, one at a time in each page that does this.
    private func drawSheets(_ pass: PreviewPass, _ renderer: PreviewRenderer) async throws {
        while pass.completed.count < pass.urls.count {
            // Yield to the editor during a handoff and to the layout picker's tiles, and re-read the viewport after every capture.
            while pending != nil || layoutPreviewBusy { try await Task.sleep(for: .milliseconds(30)) }
            try Task.checkCancellation()
            let document = canvas.document
            let lacking = Set(document.sheets.indices.filter { !document.sheets[$0].isReadable })
            guard let index = nextPreviewIndex(excluding: pass.completed, selected: requested,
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
                    sidebar.previewOwed(index)
                    // The preview it has shows its pictures as they were: better than none until the next is done.
                    if document.sheets[index].isReadable { continue }
                }
                try await show(preview, at: index, pass)
                fputs("Preview: sheet \(index + 1) at \(pass.milliseconds) ms (\(preview.times))\n", stderr)
            } catch { try failed(index, error, pass) }
        }
        pass.pagesDrawing -= 1
    }

    /// A sheet may have left the editor meanwhile, and its picture is its preview then.
    private func needsPreview(_ index: Int, _ pass: PreviewPass) -> Bool {
        pass.isRefresh || !canvas.document.sheets[index].isReadable || sidebar.isPreviewOwed(index)
    }

    /// Whether the window still shows the sheet as `pass` draws it. Spreads can come and go while a sheet is drawn, before another pass replaces this one.
    private func isCurrent(_ index: Int, _ pass: PreviewPass) -> Bool {
        pass.urls.indices.contains(index) && previewURLs.indices.contains(index) && canvas.document.sheets.indices.contains(index) && previewURLs[index] == pass.urls[index]
    }

    /// The sheets that were still drawing their pictures, once these are done. They begin when every visible sheet has a
    /// preview, so they hold up none of those, and run beside the sheets out of view: visible ones first here too.
    private func drawPictures(_ pass: PreviewPass, _ newRenderer: () async throws -> PreviewRenderer) async throws {
        var renderer: PreviewRenderer?
        do {
            while true {
                while pending != nil || pass.lacksVisible(canvas.document) { try await Task.sleep(for: .milliseconds(30)) }
                try Task.checkCancellation()
                let document = canvas.document
                guard let index = nextPreviewIndex(excluding: Set(0..<max(pass.urls.count, document.sheets.count)).subtracting(pass.incomplete), selected: requested,
                                                   frames: document.sheetFrames, visible: document.visibleRect) else {
                    // One that is being drawn may have to give way, and is taken up again then.
                    if pass.isDrawn, pass.picturing == 0 {
                        if previewPass === pass { previewPass = nil }
                        break
                    }
                    try await Task.sleep(for: .milliseconds(30))
                    continue
                }
                pass.incomplete.remove(index)
                guard isCurrent(index, pass) else { continue }
                pass.picturing += 1
                defer { pass.picturing -= 1 }
                if renderer == nil { renderer = try await newRenderer() }
                guard let page = renderer else { break }
                // A picture can take a minute. A page that is closed answers at once, so one that waits for a sheet nobody
                // looks at any more gives way to one that is looked at, and to the end of the pass.
                var gaveWay = false
                let watch = Task { @MainActor in
                    while !Task.isCancelled, !pass.isEclipsed(index, canvas.document) { try? await Task.sleep(for: .milliseconds(100)) }
                    guard !Task.isCancelled else { return }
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
                    try await show(preview, at: index, pass)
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
        guard changesToShow.isEmpty else { return }
        if let pass = previewPass, isCurrent(index, pass) {
            // A pass that has yet to come to the sheet finds out by itself, unless it has a preview by then.
            pass.incomplete.insert(index)
        } else { drawOutdatedPreviews() }
    }

    private func show(_ preview: SheetPreview, at index: Int, _ pass: PreviewPass) async throws {
        let document = canvas.document
        let file = previewFile(index)
        let link = cacheLink(for: preview, at: index, url: pass.urls[index], in: pass)
        // Bookkeeping stays before the await so a live capture that begins while this writes/decodes marks
        // `capturedSheet = index` and supersedes this token rather than being wiped after the write returns.
        capturedSheet = nil
        let token = beginPreviewWrite(for: file)
        let item = try await previewWriter.write(preview.png, places: preview.places, to: file, cacheLink: link)
        try Task.checkCancellation()
        guard isCurrent(index, pass) else { return }
        guard isLatestPreviewWrite(token, for: file) else {
            if capturedSheet == index { sidebar.sync() }
            return
        }
        await prepareReplacement(item, at: index)
        try Task.checkCancellation()
        guard isCurrent(index, pass) else { return }
        guard isLatestPreviewWrite(token, for: file) else {
            if capturedSheet == index { sidebar.sync() }
            return
        }
        document.sheets[index] = item
        // Unless it is a capture by now.
        if capturedSheet != index { note(preview.pictures, of: index) }
        // A capture of the sheet that came while this was decoded has replaced the file, and says itself what the sheet is owed.
        if capturedSheet == index { sidebar.sync() }
        else if pass.incomplete.contains(index) { sidebar.previewOwed(index) } else { sidebar.previewReady(index) }
        // A format changed outside the app resizes the sheet under the live editor.
        if index == active { placeBrowser() }
    }

    /// Everything is drawn: what the window shows of each sheet is how it looks in the book of the pass, also of those the pass had no need to draw, for they look the
    /// same in it. So the next launch shows them all, whichever edit came last.
    private func keepPreviews(_ pass: PreviewPass, _ identity: Task<PreviewCache.Identity?, Never>) {
        guard changesToShow.isEmpty, let ids = sidebar.state?.ids, previewURLs == pass.urls, ids.count == canvas.document.sheets.count, ids.count == pass.urls.count else { return }
        let cache = previewCache
        let held = cache.hold(ids.indices.filter { canvas.document.sheets[$0].isReadable && !sidebar.dirtyIDs.contains(ids[$0]) && !lackingPreviews.contains(ids[$0]) }
            .map { ($0, RenderURL.spread(pass.urls[$0]), previewFile($0)) })
        Task.detached(priority: .utility) { cache.keep(held, identity: await identity.value) }
    }

    func note(_ pictures: SheetPreview.Pictures, of index: Int) {
        guard let ids = sidebar.state?.ids, ids.indices.contains(index) else { return }
        if pictures == .drawn { lackingPreviews.remove(ids[index]) } else { lackingPreviews.insert(ids[index]) }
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
        let formatRatio: CGFloat? = shownSheets.flatMap { sheets in
            guard let width = sheets.info.sheetWidthMM, let height = sheets.info.sheetHeightMM, width > 0 else { return nil }
            return CGFloat(height / width)
        }
        let (cached, current, outdated): ([Int: SheetItem], Set<Int>, Set<Int>) = await Task.detached(priority: .userInitiated) {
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
        }.value
        guard !Task.isCancelled, !coordinator.isClosing else { return [] }
        LaunchClock.note("cached previews")
        fputs("Preview cache: \(current.count) of \(urls.count) sheets cached, \(outdated.count) as they were before\n", stderr)
        guard !cached.isEmpty else { return [] }
        let reference = cached[first] ?? cached.keys.sorted().compactMap { cached[$0] }.first
        let size = reference?.pixelSize ?? CGSize(width: PreviewCache.width, height: 1600)
        previewURLs = urls
        currentRevision = RenderURL.revision(urls[first])
        showItems(urls.indices.map { cached[$0] ?? SheetItem(url: previewFile($0), placeholderSize: size) })
        if let ids = sidebar.state?.ids { sidebar.markDirty(Set(outdated.filter(ids.indices.contains).map { ids[$0] })) }
        select(first)
        return current
    }
}

/// What the pages of a preview pass share.
@MainActor
final class PreviewPass {
    let urls: [String]
    let isRefresh: Bool
    var identity: PreviewCache.Identity?
    /// The sheets that were rendered, or are being rendered, or need not be.
    var completed: Set<Int> = []
    /// Those shown without the pictures their template draws, whose turn to be rendered with them has not come.
    var incomplete: Set<Int> = []
    /// The sheets being rendered for the first time.
    var current: Set<Int> = []
    /// How many pages still render sheets for the first time, and how many are waiting for a sheet's pictures.
    var pagesDrawing = 1, picturing = 0
    /// Every sheet was rendered once: `incomplete` gets no more.
    var isDrawn: Bool { pagesDrawing == 0 }
    /// How many pages draw at once. On a book of 43 sheets with 14 maps, on a Mac with 12 cores, one of each took 19 s, two of each 13 s, and three of each 12 s.
    static let sheetPages = 2, picturePages = 2
    var failures = 0
    private let started = ProcessInfo.processInfo.systemUptime
    var milliseconds: Int { Int((ProcessInfo.processInfo.systemUptime - started) * 1000) }

    init(urls: [String], isRefresh: Bool) { (self.urls, self.isRefresh) = (urls, isRefresh) }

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

/// Serializes all preview file writes and immediate cache hard-links for one window on a dedicated off-main FIFO
/// queue. Callers enqueue synchronously from the main actor before suspending, so write order on disk matches
/// main-actor state order and cache hard-links always capture the exact file written by that job.
final class PreviewFileWriter: @unchecked Sendable {
    struct CacheLink: Sendable {
        let cache: PreviewCache
        let index: Int
        let spread: String?
        let identity: PreviewCache.Identity
    }

    private struct Job: @unchecked Sendable {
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
