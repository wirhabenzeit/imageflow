import AppKit
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageIO

/// The page reported that the sheet cannot render; anything else (a document still loading) is retried.
private struct RenderFailure: Error { let message: String }

/// Previews, pictured in a hidden page of their own (HiddenPage.inc) that loads one render after another: template code
/// runs there without the editor's cookie or storage, and is answered by `PreviewSource` alone. The image is the app's and stays in its memory.
@MainActor
final class CEFPreviewRenderer: PreviewRenderer {
    private let pages: HiddenPageHost
    private let source: PreviewSource
    /// Its backing scale is the page's, so a preview's text and hairlines are drawn for the display it is shown on.
    private let window: NSWindow
    /// The page in use, with what it was opened with: another origin list or display needs another page.
    private var page: (id: String, view: HiddenView, network: [String], scale: Double, batches: Int)?
    /// The sheet the page shows, by the address it was asked for with, the one it has there, and where it is once all of it is drawn.
    private var sheetShown: (asked: String, url: String, drawn: CGRect?)?
    /// Set by close(); checked by sheet() so a closed renderer stops retrying instead of spinning.
    private var closed = false

    var beforePictured: (@MainActor () async -> Void)?

    // Serializes concurrent calls; the page is reused.
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// How long one sheet or batch may take.
    private static let budget: TimeInterval = 60
    /// How long a sheet may take whose pictures are waited for: each has a minute of its own (src/render-budget.ts), and
    /// a sheet draws two at a time.
    private static let picturesBudget: TimeInterval = 150
    /// How long beyond a script's own limit the app waits for the page to answer before it gives the page up.
    private static let grace = 5000

    init(pages: HiddenPageHost, source: PreviewSource, window: NSWindow) {
        self.pages = pages
        self.source = source
        self.window = window
    }

    func sheet(url: String, pixelWidth: Int, waitForPictures: Bool) async throws -> SheetPreview {
        let scale = Double(window.backingScaleFactor)
        // Only the visible viewport is pictured, so the viewport must be at least this many points wide for a
        // full-resolution sheet.
        return try await sheet(url: url, side: CGFloat(pixelWidth) / scale, scale: scale, waitForPictures: waitForPictures) { view, rect in
            let png = try await view.capture(rect, scale: Double(pixelWidth) / (rect.width * scale), timeout: .seconds(30))
            return try await Self.resized(png, pixelWidth: pixelWidth)
        }
    }

    /// The picture of the part has to fit into the viewport, not the whole sheet at this size.
    private static func detailSide(_ width: CGFloat, scale: Double) -> CGFloat { max(600, (width / scale).rounded(.up)) }

    func prepareDetail(url: String, width: CGFloat) async throws {
        let scale = Double(detailScale)
        _ = try await sheet(url: url, side: Self.detailSide(width, scale: scale), scale: scale, waitForPictures: false) { _, _ in Data() }
    }

    #if IMAGEFLOW_RELEASE
    private var detailScale: CGFloat { window.backingScaleFactor }
    #else
    private var detailScale: CGFloat { EditorPresentation.backingScale ?? window.backingScaleFactor }
    #endif
    /// Set when no frame came that shows the part asked for: parts are captured from then on, which takes longer.
    var onlyCaptures = false
    /// The page may be showing a part of itself, with its marks.
    private var showsPart = false

    func detail(url: String, part: CGRect, pixelWidth: CGFloat) async throws -> (image: CGImage, part: CGRect)? {
        let scale = Double(detailScale)
        var painted: (image: CGImage, part: CGRect)?
        let preview = try await sheet(url: url, side: Self.detailSide(part.width * pixelWidth, scale: scale), scale: scale, waitForPictures: true, picturesStep: 200) { view, rect in
            if !self.onlyCaptures, let page = PagePart(part, of: rect, pixelWidth: pixelWidth, deviceScale: scale) {
                do {
                    self.showsPart = true
                    // The page would be closed with a job that is cancelled, and this one does not take long.
                    if let image = try await self.finishing({ try await view.paint(page, timeout: .seconds(5)) }) {
                        painted = (image, page.part)
                        return Data()
                    }
                } catch let failure as HiddenPageFailure where !view.isGone {
                    fputs("Detail: \(failure.localizedDescription)\n", stderr)
                }
                self.onlyCaptures = true
            }
            if self.showsPart {
                self.showsPart = false
                _ = await view.evaluate(PagePart.unmark, timeout: .seconds(5))
                view.resize(view.viewport)
            }
            let clip = CGRect(x: rect.minX + part.minX * rect.width, y: rect.minY + part.minY * rect.height, width: part.width * rect.width, height: part.height * rect.height)
            let density = Double(pixelWidth) / (rect.width * scale)
            // A higher viewport leaves the sheet as wide as it is, and so where it is.
            if Self.grow(view, toFitWidth: view.viewport.width, height: clip.height * density) { try await Task.sleep(for: .milliseconds(25)) }
            return try await view.capture(clip, scale: density, timeout: .seconds(30))
        }
        guard preview.pictures == .drawn else { return nil }
        if let painted { return painted }
        let image = try await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(preview.png as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
                throw EditorError("The snapshot was not a PNG image.")
            }
            return image
        }.value
        return (image, part)
    }

    /// Opens the sheet in a viewport at least `side` points wide, waits until it is drawn, and has `take` picture it where it is there. One that the page
    /// shows already is not laid out again. `picturesStep`: after so many milliseconds of waiting for its pictures it hears that it was cancelled.
    private func sheet(url: String, side minSide: CGFloat, scale: Double, waitForPictures: Bool, picturesStep: Int = 30000, take: (HiddenView, CGRect) async throws -> Data) async throws -> SheetPreview {
        await acquire()
        defer { release() }
        try requireOpen()

        let begun = ProcessInfo.processInfo.systemUptime
        var times: [String] = []
        func note(_ step: String) { times.append("\(step) \(Int((ProcessInfo.processInfo.systemUptime - begun) * 1000))") }
        var reused: (view: HiddenView, url: String)?, isReusing = false
        var shown: (view: HiddenView, url: String)
        if let page, let there = sheetShown, there.asked == url, !page.view.isGone, page.scale == scale, page.view.viewport.width >= minSide {
            if let rect = there.drawn {
                do {
                    return SheetPreview(png: try await take(page.view, rect), pictures: .drawn, times: "", places: nil)
                } catch let failure as HiddenPageFailure {
                    try requirePage(page.view, failure.reply.failure, failure.reply.message)
                }
            }
            shown = (page.view, there.url)
        } else if let again = try await reusable(url, side: minSide, scale: scale) {
            (reused, shown, isReusing) = (again, again, true)
        } else {
            shown = try await show(url, side: minSide, scale: scale)
            note("loaded")
        }
        var view = shown.view
        sheetShown = nil

        let started = ProcessInfo.processInfo.systemUptime
        let deadline = started + (waitForPictures ? Self.picturesBudget : Self.budget)
        // The last look is left to picture the sheet without them.
        let picturesDeadline = waitForPictures ? deadline - Self.budget / 2 : started
        var problem = "the renderer did not respond"
        while ProcessInfo.processInfo.systemUptime < deadline {
            try requireOpen()
            let now = ProcessInfo.processInfo.systemUptime
            let remaining = max(500, Int((deadline - now) * 1000))
            let timeoutMs = min(remaining, 30000)
            let picturesMs = min(max(0, Int((picturesDeadline - now) * 1000)), timeoutMs / 2, picturesStep)
            let reply = await view.evaluate(Self.readyScript(url: shown.url, timeoutMs: timeoutMs, picturesMs: picturesMs, reusing: isReusing),
                                            timeout: .milliseconds(timeoutMs + Self.grace))
            let wasReusing = isReusing
            isReusing = false
            if let failure = reply.failure {
                try requirePage(view, failure, reply.message)
                problem = reply.message ?? failure
                if wasReusing {
                    reused = nil
                    shown = try await show(url, side: minSide, scale: scale)
                    view = shown.view
                    continue
                }
            } else if let object = reply.value.flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }),
                      let state = object["state"] as? String {
                if state == "error" { throw EditorError(object["message"] as? String ?? "The sheet failed to render.") }
                if state == "navigate", wasReusing {
                    reused = nil
                    shown = try await show(url, side: minSide, scale: scale)
                    view = shown.view
                    continue
                }
                if state == "ready" {
                    page?.batches += 1
                    guard let x = (object["x"] as? NSNumber)?.doubleValue, let y = (object["y"] as? NSNumber)?.doubleValue,
                          let width = (object["width"] as? NSNumber)?.doubleValue,
                          let height = (object["height"] as? NSNumber)?.doubleValue, width >= 1, height >= 1 else {
                        throw EditorError("The renderer reported invalid sheet bounds.")
                    }
                    note("ready")
                    let pictures = (object["pictures"] as? String).flatMap(SheetPreview.Pictures.init) ?? .drawn
                    if pictures == .drawing, ProcessInfo.processInfo.systemUptime < picturesDeadline {
                        problem = "its pictures are still being drawn"
                        continue
                    }
                    // The sheet is fitted to the viewport's width by its rounded layout width, so it can come out a
                    // fraction of a pixel wider. Growing for that widens the sheet too, without end: the fraction is
                    // left out of the picture instead.
                    let shownWidth = width - max(0, x + width - view.viewport.width)
                    let fits = width - shownWidth <= 1
                    if Self.grow(view, toFitWidth: fits ? view.viewport.width : x + width, height: y + height) {
                        // A portrait (or oversized) sheet exceeded the viewport; let the resize
                        // settle, then re-measure before capturing.
                        try await Task.sleep(for: .milliseconds(25))
                        continue
                    }
                    do {
                        let rect = CGRect(x: x, y: y, width: shownWidth, height: height)
                        let png = try await take(view, rect)
                        sheetShown = (url, shown.url, pictures == .drawn ? rect : nil)
                        note("pictured")
                        let places = object["places"].flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { try? JSONDecoder().decode(SheetPlaces.self, from: $0) }
                        return SheetPreview(png: png, pictures: pictures, times: times.joined(separator: ", ") + "; script: " + (object["times"] as? String ?? ""), places: places)
                    } catch let failure as HiddenPageFailure {
                        try requirePage(view, failure.reply.failure, failure.reply.message)
                        problem = failure.localizedDescription
                    }
                } else {
                    problem = state == "navigate" ? "navigation did not commit" : "unexpected renderer state \(state)"
                }
            } else {
                problem = "unreadable renderer response"
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw EditorError("Timed out preparing the sheet preview: \(problem)")
    }

    /// Captures the tiles of one batch layout page (`?view=layouts&spread=…`), each a PNG
    /// `tilePixelWidth` wide keyed by the choice it renders: the layout's ID, or `"__blank__"` for the
    /// blank page a full facing sheet can split off. The page stays, and draws the next batch without being loaded again;
    /// the render draws its tiles in a four-column grid sized by the viewport, so the viewport only ever grows.
    ///
    /// The user goes from sheet to sheet faster than a page loads. So a cancelled batch ends its step first, which is short, instead of closing the
    /// page; only one that waits for pictures is told to stop.
    func pngBatch(url: String, tilePixelWidth: Int, waitForPictures: Bool) async throws -> PreviewBatchResult {
        await acquire()
        defer { release() }
        try requireOpen()

        let scale = Double(window.backingScaleFactor), begun = ProcessInfo.processInfo.systemUptime
        var times: [String] = []
        func note(_ step: String) { times.append("\(step) \(Int((ProcessInfo.processInfo.systemUptime - begun) * 1000))") }
        let side = PreviewBatch.viewportWidth(tilePixelWidth: tilePixelWidth, backingScale: scale)
        sheetShown = nil
        let sentinel = PreviewSentinel(), address = sentinel.address(url, restoredOnly: !waitForPictures)
        var reused = try await reusable(address, side: side, scale: scale)
        var isReusing = reused != nil

        let deadline = begun + Self.budget
        var problem = "the renderer did not respond"
        while ProcessInfo.processInfo.systemUptime < deadline {
            try requireOpen()
            let shown: (view: HiddenView, url: String)
            if let reused { shown = reused } else {
                shown = try await finishing { try await self.show(address, side: side, scale: scale) }
                reused = shown
                note("loaded")
                try requireOpen()
            }
            let view = shown.view, remaining = max(500, Int((deadline - ProcessInfo.processInfo.systemUptime) * 1000))
            let timeoutMs = isReusing ? remaining : min(remaining, 30000)
            let script = PreviewBatch.readyScript(url: shown.url, timeoutMs: timeoutMs, reusing: isReusing, isPainted: true)
            let reply = await withTaskCancellationHandler {
                await Task { await view.evaluate(script, timeout: .milliseconds(timeoutMs + Self.grace)) }.value
            } onCancel: {
                guard waitForPictures else { return }
                Task { @MainActor in await self.stopWaiting(view) }
            }
            // Drawn once, a batch is only measured again.
            let wasReusing = isReusing
            isReusing = false
            if let failure = reply.failure {
                try requirePage(view, failure, reply.message)
                problem = reply.message ?? failure
                // It may not have begun.
                if wasReusing { reused = nil }
            } else {
                switch PreviewBatch.answer(reply.value) {
                case .failed(let message):
                    // What a batch that failed leaves on the page is not drawn over.
                    discard()
                    throw EditorError(message)
                case .ready(let tiles, let drawn):
                    page?.batches += 1
                    note("drawn")
                    try requireOpen()
                    // The page clips at its viewport (only the visible viewport is pictured), so grow
                    // the view until every tile is inside it. Growth does not move the grid — nothing in the
                    // batch page observes resizes — it only reveals more of it, but the tiles are measured
                    // again anyway so the capture always matches what is drawn now.
                    let content = tiles.reduce(CGRect(origin: .zero, size: drawn.size)) { $0.union($1.rect) }
                    if Self.grow(view, toFitWidth: content.maxX, height: content.maxY + PreviewSentinel.height) {
                        try await Task.sleep(for: .milliseconds(20))
                        continue
                    }
                    await beforePictured?()
                    try requireOpen()
                    do {
                        let images = try await captureTiles(tiles, above: drawn.size.height, sentinel, in: view, scale: scale, tilePixelWidth: tilePixelWidth)
                        note("pictured")
                        return PreviewBatchResult(images: images, isOwed: drawn.isOwed, times: times.joined(separator: ", ") + "; script: " + drawn.times)
                    } catch let failure as HiddenPageFailure {
                        try requirePage(view, failure.reply.failure, failure.reply.message)
                        problem = failure.localizedDescription
                    }
                case .rendering:
                    problem = "the layout previews are still rendering"
                    // The page cannot draw this one, whose template is another: it is loaded again.
                    if wasReusing { reused = nil; continue }
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw EditorError("Timed out preparing the layout previews: \(problem)")
    }

    /// The page as the last batch left it, if it can draw another one, and the batch's address there.
    private func reusable(_ url: String, side: CGFloat, scale: Double) async throws -> (view: HiddenView, url: String)? {
        guard let current = page, !current.view.isGone, current.scale == scale, (1..<Self.maxBatches).contains(current.batches) else { return nil }
        let preview = try await source.prepare(current.id, url)
        try requireOpen()
        guard preview.network == current.network else { return nil }
        _ = Self.grow(current.view, toFitWidth: side, height: side)
        return (current.view, preview.url)
    }
    /// A page is loaded again after this many batches: what it holds, and the requests it may send, have an end.
    private static let maxBatches = 200

    /// Does the work to its end, also when the task is cancelled meanwhile: a page is closed with a job that is cancelled.
    private func finishing<Value: Sendable>(_ work: @escaping @MainActor () async throws -> Value) async throws -> Value {
        try await Task { try await work() }.value
    }

    /// Nobody wants the pictures any more that a batch on this page waits for.
    private func stopWaiting(_ view: HiddenView) async {
        guard let page, page.view === view else { return }
        // Loading, it would not hear.
        if page.batches == 0 { return discard() }
        _ = await view.evaluate("window.imageflowStopPanelBatch?.()", timeout: .seconds(5))
    }

    /// The tallest part of the page that is pictured at once, in points: a surface has at most 16384 pixels.
    private static let maxCaptureHeight: CGFloat = 3000

    /// Pictures the grid, in one piece unless it is very tall, and cuts out each measured tile as a PNG `tilePixelWidth` wide, keyed by the choice it
    /// renders (its layout ID, or `"__blank__"`). Picturing each tile by itself takes some three frames of the page for each. `bottom`: where the tiles end and the strip
    /// is, without which the picture is older than the tiles.
    private func captureTiles(_ tiles: [PreviewTile], above bottom: CGFloat, _ sentinel: PreviewSentinel, in view: HiddenView, scale: Double,
                              tilePixelWidth: Int) async throws -> [String: CGImage] {
        var parts: [(rect: CGRect, tiles: [PreviewTile])] = []
        for tile in tiles.sorted(by: { $0.rect.minY < $1.rect.minY }) {
            if let last = parts.last, tile.rect.maxY - last.rect.minY <= Self.maxCaptureHeight { parts[parts.count - 1] = (last.rect.union(tile.rect), last.tiles + [tile]) }
            else { parts.append((tile.rect, [tile])) }
        }
        let strip = CGRect(x: 0, y: bottom, width: PreviewSentinel.cell * Double(PreviewSentinel.cells), height: PreviewSentinel.height)
        parts[parts.count - 1].rect = parts[parts.count - 1].rect.union(strip)
        var images: [String: CGImage] = [:]
        // The part with the strip first: once it is there, so is everything above.
        for (index, part) in parts.enumerated().reversed() {
            let rect = part.rect.integral, strip = index == parts.count - 1 ? strip : nil
            for attempt in 0... {
                try requireOpen()
                // Layout tiles are immediately decoded into in-memory CGImages on an opaque white page, never saved as
                // lossless PNGs; JPEG cuts Chromium capture encoding, IPC Base64 payload and ImageIO decoding sharply.
                let encoded = try await finishing { try await view.capture(rect, scale: 1, jpegQuality: 92, timeout: .seconds(30)) }
                if let found = try await Self.tiles(part.tiles, in: encoded, of: rect, strip, sentinel, pixelWidth: tilePixelWidth) {
                    images.merge(found) { $1 }
                    break
                }
                guard attempt < 20 else { throw EditorError("The layout previews were not painted.") }
                try await Task.sleep(for: .milliseconds(20 * (attempt + 1)))
            }
        }
        return images
    }

    /// Off the main thread. Nil when the strip is not in the image.
    nonisolated private static func tiles(_ tiles: [PreviewTile], in png: Data, of rect: CGRect, _ strip: CGRect?, _ sentinel: PreviewSentinel,
                                          pixelWidth: Int) async throws -> [String: CGImage]? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            throw EditorError("The snapshot was not a PNG image.")
        }
        let scale = CGFloat(image.width) / rect.width
        func pixels(_ part: CGRect) -> CGRect {
            let left = ((part.minX - rect.minX) * scale).rounded(), top = ((part.minY - rect.minY) * scale).rounded()
            return CGRect(x: left, y: top, width: ((part.maxX - rect.minX) * scale).rounded() - left, height: ((part.maxY - rect.minY) * scale).rounded() - top)
        }
        if let strip, !sentinel.isIn(image, at: pixels(strip)) { return nil }
        return try await withThrowingTaskGroup(of: (String, CGImage).self) { group in
            for tile in tiles {
                let place = pixels(tile.rect)
                group.addTask {
                    guard let part = image.cropping(to: place) else { throw EditorError("A layout preview is outside its page.") }
                    return (tile.id, try PreviewImage.tile(part, maxEdge: pixelWidth))
                }
            }
            return try await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
    }

    func close() async {
        // Without the mutex: an in-flight sheet() hears from the closed page at once and stops, so close() never
        // waits for a render that should be abandoned anyway.
        closed = true
        discard()
    }

    private func requireOpen() throws {
        if closed { throw EditorError("The preview renderer is closed.") }
        try Task.checkCancellation()
    }

    /// A page whose renderer ended or that did not answer in time is gone: the next preview gets a new one, and this
    /// one is not asked again.
    private func requirePage(_ view: HiddenView, _ failure: String?, _ message: String?) throws {
        guard view.isGone else { return }
        try requireOpen()
        throw EditorError("The preview page is no longer available: \(message ?? failure ?? "it closed")")
    }

    /// Sends the page to the render at `url`, a new page if there is none it can go there in, and waits for the
    /// document. Returns the page with the address it has there.
    private func show(_ url: String, side: CGFloat, scale: Double) async throws -> (view: HiddenView, url: String) {
        if let current = page, !current.view.isGone, current.scale == scale {
            let preview = try await source.prepare(current.id, url)
            try requireOpen()
            _ = Self.grow(current.view, toFitWidth: side, height: side)
            if preview.network == current.network, current.view.navigate(to: preview.url) {
                page?.batches = 0
                try await current.view.loaded(timeout: .seconds(Self.budget))
                return (current.view, preview.url)
            }
        }
        discard()
        let id = "preview-" + UUID().uuidString
        let preview = try await source.prepare(id, url)
        try requireOpen()
        let source = source, network = preview.network
        guard let view = pages.openView(id, url: preview.url, network: network,
                                        viewport: CGSize(width: side, height: side), scale: scale, load: {
            [weak source] resource, upload in
            guard let source else { throw CancellationError() }
            return try await source.load(id, resource, upload)
        }, answer: source.answer) else { throw EditorError("Cannot create the preview page.") }
        page = (id, view, network, scale, 0)
        try await view.loaded(timeout: .seconds(Self.budget))
        return (view, preview.url)
    }

    private func discard() {
        guard let page else { return }
        (self.page, sheetShown) = (nil, nil)
        page.view.close()
    }

    /// Grows the page's viewport so it covers `width` × `height` points. Returns whether it changed. Only ever grows.
    private static func grow(_ view: HiddenView, toFitWidth width: CGFloat, height: CGFloat) -> Bool {
        let size = view.viewport
        let grown = CGSize(width: max(size.width, width.rounded(.up)), height: max(size.height, height.rounded(.up)))
        guard grown.width > size.width + 0.5 || grown.height > size.height + 0.5 else { return false }
        view.resize(grown)
        return true
    }

    /// Off the main thread when a resize is actually needed; a PNG already at `pixelWidth` returns at once from its 24-byte header.
    private static func resized(_ png: Data, pixelWidth: Int) async throws -> Data {
        if let size = PreviewImage.pngDimensions(png), Int(size.width) == pixelWidth { return png }
        return try await Task.detached(priority: .userInitiated) {
            try PreviewImage.png(png, pixelWidth: pixelWidth)
        }.value
    }

    // MARK: - Async mutex

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            let next = waiters.removeFirst()
            next.resume()
        }
    }

    /// Waits until the page shows `url`'s sheet with fonts and images decoded, and up to `picturesMs` for the pictures its
    /// template draws, and returns its bounds and what became of those pictures.
    private static func readyScript(url: String, timeoutMs: Int, picturesMs: Int, reusing: Bool = false) -> String {
        """
        (async () => {
          const expected = new URL(\(PreviewImage.jsonLiteral(url)));
          if (\(reusing)) {
            const run = window.imageflowRunSheetPreview;
            if (!run || location.origin !== expected.origin || location.pathname !== expected.pathname ||
                expected.searchParams.get('view') !== 'sheet') {
              return JSON.stringify({ state: 'navigate', href: location.href });
            }
            const ok = await run(expected.search);
            if (!ok) return JSON.stringify({ state: 'navigate', href: location.href });
          }
          const here = new URL(location.href);
          if (here.origin !== expected.origin || here.pathname !== expected.pathname ||
              here.searchParams.get('view') !== expected.searchParams.get('view') ||
              here.searchParams.get('spread') !== expected.searchParams.get('spread')) {
            return JSON.stringify({ state: 'navigate', href: here.href });
          }
          const deadline = Date.now() + \(timeoutMs);
          const times = [];
          const note = (step) => times.push(step + ' ' + Math.round(performance.now()));
          let rawStatus;
          let ready = false;
          const visibleSheet = () => [...document.querySelectorAll('.if-view-sheet .if-sheet, .if-view-sheet .if-cover-sheet')]
            .find((node) => !node.closest('[hidden]') && node.getBoundingClientRect().width > 0 && node.getBoundingClientRect().height > 0);
          while (Date.now() < deadline) {
            const status = window.imageflowRenderStatus;
            if (status) {
              rawStatus = status;
              if (status.state === 'error') return JSON.stringify({ state: 'error', message: String(status.message ?? 'unknown render error') });
              if (status.state === 'ready' && visibleSheet()) { ready = true; break; }
            }
            // The render says when it is done; it may begin again, and is asked again then.
            const wait = new Promise((resolve) => setTimeout(resolve, 10));
            await (status || !window.imageflowRenderReady ? wait : Promise.race([wait, window.imageflowRenderReady]));
          }
          if (!rawStatus) return JSON.stringify({ state: 'error', message: 'Timed out waiting for the renderer.' });
          if (!ready) return JSON.stringify({ state: 'error', message: 'Timed out waiting for the sheet artwork.' });
          for (const step of ['data', 'template']) for (const mark of performance.getEntriesByName('tiles.' + step)) times.push(step + ' ' + Math.round(mark.startTime));
          note('ready');
          const drawn = window.imageflowSheetPictures;
          let failures = 0;
          if (drawn && \(picturesMs) > 0) {
            let timer;
            failures = await Promise.race([drawn.settle(), new Promise((resolve) => { timer = setTimeout(() => resolve(0), \(picturesMs)); })]);
            clearTimeout(timer);
          }
          note('drawn');
          await document.fonts.ready;
          const images = [...document.images];
          await Promise.all(images.map((image) => image.complete ? Promise.resolve() : new Promise((resolve) => {
            image.addEventListener('load', resolve, { once: true });
            image.addEventListener('error', resolve, { once: true });
          })));
          await Promise.all(images.map((image) => typeof image.decode === 'function' ? image.decode().catch(() => {}) : Promise.resolve()));
          note('decoded');
          await new Promise((resolve) => {
            let settled = false;
            const finish = () => { if (settled) return; settled = true; clearTimeout(timer); resolve(); };
            const timer = setTimeout(finish, 250);
            requestAnimationFrame(() => requestAnimationFrame(finish));
          });
          note('painted');
          const sheet = visibleSheet();
          if (!sheet) return JSON.stringify({ state: 'error', message: 'The rendered sheet is not visible.' });
          const rect = sheet.getBoundingClientRect();
          // None of them drawing: settle() answers at once, with the failures.
          const pictures = !drawn ? 'drawn' : drawn.drawing() ? 'drawing' : (failures || await drawn.settle()) ? 'failed' : 'drawn';
          const metadata = window.imageflowSheetMetadata?.find(({ spread }) => spread === expected.searchParams.get('spread'));
          const at = ({ page, x, y, width, height }) => ({ ...(page ? { page } : {}), x, y, width, height });
          const places = metadata && { spread: metadata.spread, places: [
            ...metadata.boxes.filter(({ type }) => type === 'photo' || type === 'markdown').map((box) => ({ kind: box.type, id: box.id, ...at(box) })),
            ...(metadata.setTargets ?? []).map((target) => ({ kind: 'set', id: target.set, ...at(target) }))] };
          return JSON.stringify({ state: 'ready', places, pictures, times: times.join(', '), x: rect.left, y: rect.top, width: rect.width, height: rect.height });
        })()
        """
    }
}
