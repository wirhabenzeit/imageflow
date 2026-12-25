import AppKit

/// The page reported that the sheet cannot render; anything else (a document still loading) is retried.
private struct RenderFailure: Error { let message: String }

/// Previews, pictured in a hidden page of their own (HiddenPage.inc) that loads one render after another: template code
/// runs there without the editor's cookie or storage, and is answered by the document service alone
/// (`preparePreview`, `pageResource`). The image is the app's and stays in its memory.
@MainActor
final class CEFPreviewRenderer: PreviewRenderer {
    private let pages: HiddenPageHost
    private let service: DocumentService
    /// Its backing scale is the page's, so a preview's text and hairlines are drawn for the display it is shown on.
    private let window: NSWindow
    /// The page in use, with what it was opened with: another origin list or display needs another page.
    private var page: (id: String, view: HiddenView, network: [String], scale: Double)?
    /// Set by close(); checked by sheet() so a closed renderer stops retrying instead of spinning.
    private var closed = false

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

    init(pages: HiddenPageHost, service: DocumentService, window: NSWindow) {
        self.pages = pages
        self.service = service
        self.window = window
    }

    func sheet(url: String, pixelWidth: Int, waitForPictures: Bool) async throws -> SheetPreview {
        await acquire()
        defer { release() }
        try requireOpen()

        // Only the visible viewport is pictured, so the viewport must be at least this many points wide for a
        // full-resolution sheet.
        let scale = Double(window.backingScaleFactor)
        let minSide = CGFloat(pixelWidth) / CGFloat(scale)
        let shown = try await show(url, side: minSide, scale: scale)
        let view = shown.view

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
            let picturesMs = min(max(0, Int((picturesDeadline - now) * 1000)), timeoutMs / 2)
            let reply = await view.evaluate(Self.readyScript(url: shown.url, timeoutMs: timeoutMs, picturesMs: picturesMs),
                                            timeout: .milliseconds(timeoutMs + Self.grace))
            if let failure = reply.failure {
                try requirePage(view, failure, reply.message)
                problem = reply.message ?? failure
            } else if let object = reply.value.flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }),
                      let state = object["state"] as? String {
                if state == "error" { throw EditorError(object["message"] as? String ?? "The sheet failed to render.") }
                if state == "ready" {
                    guard let x = (object["x"] as? NSNumber)?.doubleValue, let y = (object["y"] as? NSNumber)?.doubleValue,
                          let width = (object["width"] as? NSNumber)?.doubleValue,
                          let height = (object["height"] as? NSNumber)?.doubleValue, width >= 1, height >= 1 else {
                        throw EditorError("The renderer reported invalid sheet bounds.")
                    }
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
                        try await Task.sleep(for: .milliseconds(50))
                        continue
                    }
                    do {
                        let png = try await view.capture(CGRect(x: x, y: y, width: shownWidth, height: height),
                                                         scale: Double(pixelWidth) / (shownWidth * scale), timeout: .seconds(30))
                        return SheetPreview(png: try await Self.resized(png, pixelWidth: pixelWidth), pictures: pictures)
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
            try await Task.sleep(for: .milliseconds(50))
        }
        throw EditorError("Timed out preparing the sheet preview: \(problem)")
    }

    /// Captures the tiles of one batch layout page (`?view=layouts&spread=…`), each a PNG
    /// `tilePixelWidth` wide keyed by the choice it renders: the layout's ID, or `"__blank__"` for the
    /// blank page a full facing sheet can split off. The hidden page is reused like sheet()'s; the render
    /// draws its tiles in a four-column grid sized by the viewport, so the viewport only ever grows.
    func pngBatch(url: String, tilePixelWidth: Int) async throws -> PreviewBatchResult {
        await acquire()
        defer { release() }
        try requireOpen()

        let scale = Double(window.backingScaleFactor)
        let side = PreviewBatch.viewportWidth(tilePixelWidth: tilePixelWidth, backingScale: scale)
        let shown = try await show(url, side: side, scale: scale)
        let view = shown.view

        let deadline = ProcessInfo.processInfo.systemUptime + Self.budget
        var problem = "the renderer did not respond"
        while ProcessInfo.processInfo.systemUptime < deadline {
            try requireOpen()
            let remaining = max(500, Int((deadline - ProcessInfo.processInfo.systemUptime) * 1000))
            let timeoutMs = min(remaining, 30000)
            let reply = await view.evaluate(PreviewBatch.readyScript(url: shown.url, timeoutMs: timeoutMs),
                                            timeout: .milliseconds(timeoutMs + Self.grace))
            if let failure = reply.failure {
                try requirePage(view, failure, reply.message)
                problem = reply.message ?? failure
            } else {
                switch PreviewBatch.answer(reply.value) {
                case .failed(let message):
                    throw EditorError(message)
                case .ready(let tiles, let targets):
                    // The page clips at its viewport (only the visible viewport is pictured), so grow
                    // the view until every tile is inside it. Growth does not move the grid — nothing in the
                    // batch page observes resizes — it only reveals more of it, but the tiles are measured
                    // again anyway so the capture always matches what is drawn now.
                    let content = tiles.reduce(CGRect.null) { $0.union($1.rect) }
                    if Self.grow(view, toFitWidth: content.maxX, height: content.maxY) {
                        try await Task.sleep(for: .milliseconds(50))
                        continue
                    }
                    do {
                        let pngs = try await captureTiles(tiles, in: view, scale: scale, tilePixelWidth: tilePixelWidth)
                        return PreviewBatchResult(pngs: pngs, targets: targets)
                    } catch let failure as HiddenPageFailure {
                        try requirePage(view, failure.reply.failure, failure.reply.message)
                        problem = failure.localizedDescription
                    }
                case .rendering:
                    problem = "the layout previews are still rendering"
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw EditorError("Timed out preparing the layout previews: \(problem)")
    }

    /// Captures each measured tile as a PNG `tilePixelWidth` wide, keyed by the choice it renders (its
    /// layout ID, or `"__blank__"`). Cancellation and close land between tiles, so a batch a spread
    /// switch has already superseded stops mid-way instead of capturing the rest.
    private func captureTiles(_ tiles: [PreviewTile], in view: HiddenView, scale: Double,
                              tilePixelWidth: Int) async throws -> [String: Data] {
        var pngs: [String: Data] = [:]
        for tile in tiles {
            try requireOpen()
            let png = try await view.capture(tile.rect, scale: Double(tilePixelWidth) / (tile.rect.width * scale),
                                             timeout: .seconds(30))
            pngs[tile.id] = try await Self.resized(png, pixelWidth: tilePixelWidth)
        }
        return pngs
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
            let preview = try await service.ask(PreparePreviewRequest(page: current.id, url: url))
            try requireOpen()
            _ = Self.grow(current.view, toFitWidth: side, height: side)
            let network = reachable(preview.network)
            if network == current.network, current.view.navigate(to: preview.url) {
                try await current.view.loaded(timeout: .seconds(Self.budget))
                return (current.view, preview.url)
            }
        }
        discard()
        let id = "preview-" + UUID().uuidString
        var opened = false
        // Nobody else would tell the service that this page will never be.
        defer { if !opened { service.send(ReleasePreviewRequest(page: id)) { _ in } } }
        let preview = try await service.ask(PreparePreviewRequest(page: id, url: url))
        try requireOpen()
        let service = service, network = reachable(preview.network)
        guard let view = pages.openView(id, url: preview.url, network: network,
                                        viewport: CGSize(width: side, height: side), scale: scale, load: {
            [weak service] resource, upload in
            guard let service else { throw CancellationError() }
            return try await service.resource(page: id, url: resource, upload: upload)
        }) else { throw EditorError("Cannot create the preview page.") }
        opened = true
        page = (id, view, network, scale)
        try await view.loaded(timeout: .seconds(Self.budget))
        return (view, preview.url)
    }

    private func reachable(_ network: [String]) -> [String] { service.sites?.among(network) ?? network }

    private func discard() {
        guard let page else { return }
        self.page = nil
        page.view.close()
        service.send(ReleasePreviewRequest(page: page.id)) { _ in }
    }

    /// Grows the page's viewport so it covers `width` × `height` points. Returns whether it changed. Only ever grows.
    private static func grow(_ view: HiddenView, toFitWidth width: CGFloat, height: CGFloat) -> Bool {
        let size = view.viewport
        let grown = CGSize(width: max(size.width, width.rounded(.up)), height: max(size.height, height.rounded(.up)))
        guard grown.width > size.width + 0.5 || grown.height > size.height + 0.5 else { return false }
        view.resize(grown)
        return true
    }

    /// Off the main thread: the image is decoded to be measured.
    private static func resized(_ png: Data, pixelWidth: Int) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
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
    private static func readyScript(url: String, timeoutMs: Int, picturesMs: Int) -> String {
        """
        (async () => {
          const expected = new URL(\(PreviewImage.jsonLiteral(url)));
          const here = new URL(location.href);
          if (here.origin !== expected.origin || here.pathname !== expected.pathname ||
              here.searchParams.get('view') !== expected.searchParams.get('view') ||
              here.searchParams.get('spread') !== expected.searchParams.get('spread')) {
            return JSON.stringify({ state: 'navigate', href: here.href });
          }
          const deadline = Date.now() + \(timeoutMs);
          let rawStatus;
          let ready = false;
          const visibleSheet = () => [...document.querySelectorAll('.if-view-sheet .if-sheet')]
            .find((node) => !node.closest('[hidden]') && node.getBoundingClientRect().width > 0 && node.getBoundingClientRect().height > 0);
          while (Date.now() < deadline) {
            const status = window.imageflowRenderStatus;
            if (status) {
              rawStatus = status;
              if (status.state === 'error') return JSON.stringify({ state: 'error', message: String(status.message ?? 'unknown render error') });
              if (status.state === 'ready' && visibleSheet()) { ready = true; break; }
            }
            await new Promise((resolve) => setTimeout(resolve, 50));
          }
          if (!rawStatus) return JSON.stringify({ state: 'error', message: 'Timed out waiting for the renderer.' });
          if (!ready) return JSON.stringify({ state: 'error', message: 'Timed out waiting for the sheet artwork.' });
          const drawn = window.imageflowSheetPictures;
          let failures = 0;
          if (drawn && \(picturesMs) > 0) {
            let timer;
            failures = await Promise.race([drawn.settle(), new Promise((resolve) => { timer = setTimeout(() => resolve(0), \(picturesMs)); })]);
            clearTimeout(timer);
          }
          await document.fonts.ready;
          const images = [...document.images];
          await Promise.all(images.map((image) => image.complete ? Promise.resolve() : new Promise((resolve) => {
            image.addEventListener('load', resolve, { once: true });
            image.addEventListener('error', resolve, { once: true });
          })));
          await Promise.all(images.map((image) => typeof image.decode === 'function' ? image.decode().catch(() => {}) : Promise.resolve()));
          await new Promise((resolve) => {
            let settled = false;
            const finish = () => { if (settled) return; settled = true; clearTimeout(timer); resolve(); };
            const timer = setTimeout(finish, 250);
            requestAnimationFrame(() => requestAnimationFrame(finish));
          });
          const sheet = visibleSheet();
          if (!sheet) return JSON.stringify({ state: 'error', message: 'The rendered sheet is not visible.' });
          const rect = sheet.getBoundingClientRect();
          // None of them drawing: settle() answers at once, with the failures.
          const pictures = !drawn ? 'drawn' : drawn.drawing() ? 'drawing' : (failures || await drawn.settle()) ? 'failed' : 'drawn';
          return JSON.stringify({ state: 'ready', pictures, x: rect.left, y: rect.top, width: rect.width, height: rect.height });
        })()
        """
    }
}
