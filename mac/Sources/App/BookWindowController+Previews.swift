import AppKit
import CryptoKit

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
    /// placeholder for a frame. Install it right after, with no suspension in between.
    func prepareReplacement(_ item: SheetItem, at index: Int) async {
        await SidebarThumbnailStore.shared.prepare(item)
        let document = canvas.document
        guard document.sheetFrames.indices.contains(index), document.sheetFrames[index].intersects(document.visibleRect) else { return }
        let pixels = document.sheetFrames[index].width * window.backingScaleFactor * canvas.magnification
        await SheetImageCache.shared.prepareReplacement(item, pixelWidth: pixels)
    }

    /// Keeps a capture for the next launch, under the new content revision. Fire-and-forget on purpose: the
    /// summary POST, the 2400-pixel resize and the disk write run on a background task of their own, off the
    /// main actor, so they never block the sheet handoff that goes on without it.
    func storeInCache(_ png: Data, index: Int, previewURL: String) {
        guard let base else { return }
        let cache = previewCache
        Task.detached(priority: .utility) {
            guard let identity = await cache.identity(base: base),
                  let canonical = try? PreviewImage.png(png, pixelWidth: PreviewCache.width) else { return }
            cache.store(canonical, index: index, spread: ServiceURL.spread(previewURL), identity: identity)
        }
    }

    /// Starts a preview pass, cancelling and superseding any running one. The pass is numbered: when it ends
    /// it may clear `previewTask` only if no newer pass has replaced it, so a cancelled startup pass cannot
    /// wipe the reference of a sidebar refresh that already took over.
    func beginPreviewPass(_ urls: [String], first: Int, refreshing: Set<Int>? = nil) {
        previewGeneration += 1
        let token = previewGeneration
        let previous = previewTask
        previous?.cancel()
        previewTask = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            defer { if token == self.previewGeneration { self.previewTask = nil } }
            guard !Task.isCancelled else { return }
            do {
                try await self.generatePreviews(urls, first: first, refreshing: refreshing)
            } catch is CancellationError {
            } catch {
                let label = refreshing == nil ? "Previews failed" : "Preview refresh failed"
                self.report("\(label): \(error.localizedDescription)")
            }
        }
    }

    /// Renders the previews of `urls`, one sheet at a time, independent of the live editor. Visible sheets go first,
    /// then the selected one, then outwards. The first pass shows cached previews from an earlier launch at once;
    /// `refreshing` renders only those sheets again (after a sidebar edit).
    func generatePreviews(_ urls: [String], first: Int, refreshing: Set<Int>? = nil) async throws {
        // A sidebar edit that finishes while the window is closing must not start another preview pass.
        guard !coordinator.isClosing else { throw CancellationError() }
        guard urls.indices.contains(first), let base, let cookieName, let secret = ServiceURL.secret(base) else {
            throw EditorError("The document service sent no previews.")
        }
        let started = ProcessInfo.processInfo.systemUptime
        var identity: PreviewCache.Identity?
        var completed: Set<Int>
        if let refreshing {
            completed = Set(urls.indices).subtracting(refreshing)
        } else {
            identity = await previewCache.identity(base: base)
            completed = loadCached(urls, first: first, identity: identity)
        }
        try Task.checkCancellation()
        if completed.count == urls.count {
            fputs("Preview pass finished: \(urls.count) sheets, all cached\n", stderr)
            return
        }
        let renderer = try await engine.makePreviewRenderer(window: window, base: base, cookieName: cookieName,
                                                            secret: secret, service: service)
        do {
            var failures = 0
            if completed.isEmpty && refreshing == nil {
                // The first preview fixes the layout: every sheet of a book has the same format.
                let png = try await renderer.png(url: urls[first], pixelWidth: PreviewCache.width)
                try Task.checkCancellation()
                let file = previewFile(first)
                try png.write(to: file, options: .atomic)
                let item = SheetItem(url: file)
                guard item.isReadable else { throw EditorError("The first preview is unreadable.") }
                if let identity { previewCache.store(png, index: first, spread: ServiceURL.spread(urls[first]), identity: identity) }
                previewURLs = urls
                currentRevision = ServiceURL.revision(urls[first])
                showItems(urls.indices.map { $0 == first ? item : SheetItem(url: previewFile($0), placeholderSize: item.pixelSize) })
                fputs("First preview: sheet \(first + 1) in \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) ms\n", stderr)
                select(first)
                completed.insert(first)
            }
            while completed.count < urls.count {
                // Yield to the editor during a handoff, and re-read the viewport after every capture.
                while pending != nil { try await Task.sleep(for: .milliseconds(30)) }
                try Task.checkCancellation()
                let document = canvas.document
                guard let index = nextPreviewIndex(excluding: completed, selected: requested,
                                                   frames: document.sheetFrames, visible: document.visibleRect) else { break }
                completed.insert(index)
                guard refreshing != nil || !document.sheets[index].isReadable, previewURLs[index] == urls[index] else { continue }
                do {
                    let png = try await renderer.png(url: urls[index], pixelWidth: PreviewCache.width)
                    try Task.checkCancellation()
                    // A save can land while the old revision renders.
                    guard previewURLs[index] == urls[index], refreshing != nil || !document.sheets[index].isReadable else { continue }
                    let file = previewFile(index)
                    try png.write(to: file, options: .atomic)
                    if let identity { previewCache.store(png, index: index, spread: ServiceURL.spread(urls[index]), identity: identity) }
                    let item = SheetItem(url: file)
                    await prepareReplacement(item, at: index)
                    try Task.checkCancellation()
                    guard previewURLs[index] == urls[index] else { continue }
                    document.sheets[index] = item
                    sidebar.previewReady(index)
                    // A format changed outside the app resizes the sheet under the live editor.
                    if index == active { placeBrowser() }
                } catch {
                    try Task.checkCancellation()
                    failures += 1
                    fputs("Preview failed for sheet \(index + 1): \(error.localizedDescription)\n", stderr)
                }
            }
            fputs("Preview pass finished: \(urls.count) sheets, \(failures) failures in \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) ms\n", stderr)
        } catch {
            // The renderer must finish closing before this pass ends, on the failing path too, so nothing the
            // shutdown waits on can complete while a renderer is still open.
            await renderer.close()
            throw error
        }
        await renderer.close()
    }

    /// Shows the cached previews of an earlier launch, with placeholders for the rest, and opens the first sheet.
    /// Returns the indices that were cached.
    private func loadCached(_ urls: [String], first: Int, identity: PreviewCache.Identity?) -> Set<Int> {
        guard let identity else { return [] }
        let expected = urls.indices.map { previewCache.url(index: $0, spread: ServiceURL.spread(urls[$0]), identity: identity) }
        previewCache.prune(identity, keeping: expected)
        var cached: [Int: SheetItem] = [:]
        for index in urls.indices where previewCache.isValid(expected[index]) {
            let destination = previewFile(index)
            guard (try? PreviewCache.materialize(expected[index], at: destination)) != nil else { continue }
            let item = SheetItem(url: destination)
            if item.isReadable { cached[index] = item }
        }
        fputs("Preview cache: \(cached.count) of \(urls.count) sheets cached\n", stderr)
        guard !cached.isEmpty else { return [] }
        let reference = cached[first] ?? cached.keys.sorted().compactMap { cached[$0] }.first
        let size = reference?.pixelSize ?? CGSize(width: PreviewCache.width, height: 1600)
        previewURLs = urls
        currentRevision = ServiceURL.revision(urls[first])
        showItems(urls.indices.map { cached[$0] ?? SheetItem(url: previewFile($0), placeholderSize: size) })
        select(first)
        return Set(cached.keys)
    }
}
