import AppKit

extension CanvasApp {
    /// Decodes a replacement preview for the canvas and the sidebar before it is swapped in.
    /// Each SheetItem has a fresh ID, so without this both views show a placeholder until decoding finishes.
    func prepareReplacement(_ item: SheetItem, at index: Int) async {
        #if !WEBKIT
        if sidebar != nil { await SidebarThumbnailStore.shared.prepare(item) }
        #endif
        // Last, with no suspension before the caller installs the item: any canvas draw
        // evicts images whose ID is not yet in `sheets`.
        let document = canvas.document
        if document.sheetFrames.indices.contains(index), document.sheetFrames[index].intersects(document.visibleRect) {
            let pixels = document.sheetFrames[index].width * window.backingScaleFactor * canvas.magnification
            await SheetImageCache.shared.prepareReplacement(item, pixelWidth: pixels)
        }
    }

    func previewFile(_ index: Int) -> URL {
        #if !WEBKIT
        if let ids = sidebar?.state?.ids, ids.indices.contains(index) {
            return directory.appendingPathComponent("spread-" + sha256Hex(Data(ids[index].utf8)) + ".png")
        }
        #endif
        return directory.appendingPathComponent(String(format: "sheet-%03d.png", index + 1))
    }

    /// One renderer at a time, independent of the live editor. The starter has a
    /// uniform sheet format, so the first bitmap fixes the complete scroll layout.
    func generatePreviews(_ urls: [String], first: Int, refreshing: Set<Int>? = nil) async throws {
        guard urls.indices.contains(first) else { throw CanvasPreviewError("Invalid initial sheet.") }
        try await authorizePreviews()
        let started = ProcessInfo.processInfo.systemUptime
        let dump = ProcessInfo.processInfo.environment["CANVAS_SNAPSHOT_DUMP"]
        let cache: PreviewCacheLoad
        if let refreshing {
            cache = PreviewCacheLoad(identity: nil, cachedIndices: Set(urls.indices).subtracting(refreshing), allCached: false)
        } else {
            cache = await preparePreviewCache(urls: urls, first: first, dump: dump, started: started)
        }
        try Task.checkCancellation()
        if cache.allCached {
            let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
            fputs("Preview pass finished: \(urls.count) sheets, 0 failures in \(elapsed) ms (all cached)\n", stderr)
            return
        }
        #if WEBKIT
        guard let snapshotter else { throw SheetSnapshotError.snapshotUnavailable }
        func capture(_ url: String) async throws -> Data {
            guard let location = URL(string: url) else { throw CanvasPreviewError("Invalid preview URL.") }
            return try await snapshotter.png(url: location, pixelWidth: 2400)
        }
        #else
        let side = 2400 / window.backingScaleFactor
        guard let renderer = IFCreateBrowser(NSRect(x: 0, y: 0, width: side, height: side), urls[first]) else {
            throw CanvasPreviewError("Cannot create preview browser.")
        }
        renderer.alphaValue = 0.01
        window.contentView?.addSubview(renderer, positioned: .below, relativeTo: sidebar?.split ?? canvas)
        defer { IFCloseBrowser(renderer) }
        func capture(_ url: String) async throws -> Data {
            // The preview browser never goes back. Replace its one history
            // entry so Chromium need not retain previous sheet documents.
            if url != urls[first] {
                _ = try await cefEvaluate(renderer, "location.replace(\(Self.jsonStringLiteral(url)))")
            }
            return try await cefSnapshotRenderPreview(renderer, url: url, pixelWidth: 2400)
        }
        #endif

        var completed: Set<Int> = cache.cachedIndices
        var failures = 0
        if completed.isEmpty && refreshing == nil {
            let initial = try await capture(urls[first])
            try Task.checkCancellation()
            let file = try writePreview(initial, index: first, dump: dump)
            let item = SheetItem(url: file)
            guard item.isReadable else { throw CanvasPreviewError("Unreadable initial sheet.") }
            if let identity = cache.identity {
                _ = storePreviewInCache(initial, index: first, spread: spread(ofPreviewURL: urls[first]), identity: identity)
            }
            previewURLs = urls
            currentRevision = revision(ofPreviewURL: urls[first])
            showItems(urls.indices.map { index in
                index == first ? item : SheetItem(url: previewFile(index), placeholderSize: item.pixelSize)
            })
            fputs("First preview: sheet \(first + 1) in \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) ms\n", stderr)
            select(first)
            completed.insert(first)
        }
        while completed.count < urls.count {
            // Yield the CPU and document service during a handoff. Re-read the
            // viewport after every capture so jumps preempt offscreen work.
            while pending != nil && operation != "probe" {
                try await Task.sleep(for: .milliseconds(30))
            }
            try Task.checkCancellation()
            let document = canvas.document
            let index: Int
            if !completed.contains(first) {
                // The preview browser started on urls[first]; capture it before any
                // other sheet so its single history entry never needs to go back.
                index = first
            } else if let next = nextPreviewIndex(excluding: completed, selected: requested,
                                                  frames: document.sheetFrames, visible: document.visibleRect) {
                index = next
            } else {
                break
            }
            completed.insert(index)
            guard refreshing != nil || !document.sheets[index].isReadable, previewURLs[index] == urls[index] else { continue }
            do {
                let png = try await capture(urls[index])
                try Task.checkCancellation()
                // A save can finish while the old revision is being captured.
                guard previewURLs[index] == urls[index], refreshing != nil || !document.sheets[index].isReadable else { continue }
                let file = try writePreview(png, index: index, dump: dump)
                if let identity = cache.identity {
                    _ = storePreviewInCache(png, index: index, spread: spread(ofPreviewURL: urls[index]), identity: identity)
                }
                let item = SheetItem(url: file)
                await prepareReplacement(item, at: index)
                if Task.isCancelled { throw CancellationError() }
                guard previewURLs[index] == urls[index] else { continue }
                document.sheets[index] = item
                #if !WEBKIT
                sidebar?.previewReady(index)
                #endif
                fputs("Preview ready: sheet \(index + 1)\n", stderr)
            } catch {
                try Task.checkCancellation()
                failures += 1
                fputs("Preview failed for sheet \(index + 1): \(error.localizedDescription)\n", stderr)
            }
        }
        #if WEBKIT
        if ProcessInfo.processInfo.environment["CANVAS_KEEP_SNAPSHOTTER"] != "1" {
            await snapshotter.discard()
            self.snapshotter = nil
        }
        #endif
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        fputs("Preview pass finished: \(urls.count) sheets, \(failures) failures in \(elapsed) ms\n", stderr)
    }
}
