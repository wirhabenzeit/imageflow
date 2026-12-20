import AppKit

@MainActor
func makeEditorEngine() -> EditorEngine { CEFEngine() }

/// The editor in an embedded Chromium (CEF), the engine the Electron app's artwork and print export already use.
@MainActor
final class CEFEngine: EditorEngine {
    let name = "CEF"
    let forwardsClicks = true

    func start() throws {
        IFPrepareApplication()
        if let problem = IFStartCEF() { throw EditorError(problem) }
    }

    func makeEditorView(frame: NSRect, url: String, renderURL: String?) -> NSView? {
        let rule = NavigationRule(page: url, frames: renderURL)
        return IFCreateBrowser(frame, url, true) { rule.allows($0, isMainFrame: $1) }
    }

    func click(_ view: NSView, at point: CGPoint) {
        // Replaying a click from a preview bypasses NSView.mouseDown. Give the
        // surface keyboard focus as well as sending the click to Chromium.
        view.window?.makeFirstResponder(view)
        IFClickBrowser(view, Int32(point.x), Int32(point.y))
    }

    func evaluate(_ view: NSView, _ expression: String) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            IFCEFEvaluateJavaScript(view, expression) { result, error in
                if let error { continuation.resume(throwing: EditorError(error)) } else { continuation.resume(returning: result) }
            }
        }
    }

    /// The PNG of a CSS-pixel rect scaled by `scale`; an empty rect at the origin with scale 1 captures the viewport
    /// at its backing size.
    func capture(_ view: NSView, _ rect: CGRect, scale: Double) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            IFCEFCapturePNG(view, rect.minX, rect.minY, rect.width, rect.height, scale) { png, error in
                if let error { continuation.resume(throwing: EditorError(error)) }
                else if let png { continuation.resume(returning: png) }
                else { continuation.resume(throwing: EditorError("CEF returned no image.")) }
            }
        }
    }

    /// The live iframe fills the editor view. Capture the viewport at its backing size, so Chromium never
    /// zooms the outgoing spread during the handoff.
    func captureLiveSheet(_ view: NSView, rect: CGRect) async throws -> Data {
        guard abs(rect.minX) <= 1, abs(rect.minY) <= 1,
              abs(rect.width - view.bounds.width) <= 1, abs(rect.height - view.bounds.height) <= 1 else {
            throw EditorError("The live sheet does not fill the editor view.")
        }
        return try await capture(view, .zero, scale: 1)
    }

    func makePreviewRenderer(window: NSWindow, base: URL, cookieName: String,
                             secret: String) async throws -> PreviewRenderer {
        guard IFSetSessionCookie(base.absoluteString, cookieName, secret) else {
            throw EditorError("Could not set the preview session cookie.")
        }
        return CEFPreviewRenderer(engine: self, window: window)
    }

    /// Every browser shares CEF's global cookie store.
    func removeSessionCookie(base: URL, name: String) { IFDeleteSessionCookie(base.absoluteString, name) }

    func stop() { IFStopCEF() }
}

/// The page reported that the sheet cannot render; anything else (a browser still loading) is retried.
private struct RenderFailure: Error { let message: String }

/// A second, hidden browser in the app window that loads one render URL after another. Its single history
/// entry is replaced each time, so Chromium never keeps previous sheet documents.
@MainActor
private final class CEFPreviewRenderer: PreviewRenderer {
    private let engine: CEFEngine
    private let window: NSWindow
    private var browser: NSView?
    /// The hidden browser's rule; its page follows each URL the app loads.
    private let rule = NavigationRule(page: "about:blank")
    /// Set by close(); checked by png() so a closed renderer stops retrying instead of spinning.
    private var closed = false

    // Serializes concurrent png() calls; the hidden browser is reused.
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(engine: CEFEngine, window: NSWindow) {
        self.engine = engine
        self.window = window
    }

    private func createBrowser(side: CGFloat, url: String) -> NSView? {
        rule.page = url
        let rule = self.rule
        return IFCreateBrowser(NSRect(x: 0, y: 0, width: side, height: side), url, false) {
            rule.allows($0, isMainFrame: $1)
        }
    }

    private func load(_ url: String, in view: NSView) async throws {
        rule.page = url
        _ = try await engine.evaluate(view, "location.replace(\(PreviewImage.jsonLiteral(url)))")
    }

    func png(url: String, pixelWidth: Int) async throws -> Data {
        await acquire()
        defer { release() }
        if closed { throw EditorError("The preview renderer is closed.") }
        if Task.isCancelled { throw CancellationError() }

        let existing = browser
        let view: NSView
        if let existing {
            view = existing
        } else {
            let side = CGFloat(pixelWidth) / window.backingScaleFactor
            guard let created = createBrowser(side: side, url: url) else {
                throw EditorError("Cannot create the preview browser.")
            }
            guard let content = window.contentView else {
                // Nobody would ever own the created browser; close it instead of leaking it.
                IFCloseBrowser(created)
                throw EditorError("Cannot create the preview browser.")
            }
            created.alphaValue = 0.01
            content.addSubview(created, positioned: .below, relativeTo: content.subviews.first)
            browser = created
            view = created
        }

        // Chromium captures only the visible viewport (captureBeyondViewport: @NO), so the hidden
        // view must be at least this many points wide for a full-resolution sheet.
        let minSide = CGFloat(pixelWidth) / window.backingScaleFactor
        if Self.grow(view, toFitWidth: minSide, height: minSide) {
            try await Task.sleep(for: .milliseconds(50))
        }
        if existing != nil { try await load(url, in: view) }

        let deadline = ProcessInfo.processInfo.systemUptime + 60
        var problem = "the renderer did not respond"
        while ProcessInfo.processInfo.systemUptime < deadline {
            if closed || Task.isCancelled { throw EditorError("The preview renderer was closed.") }
            let remaining = max(500, Int((deadline - ProcessInfo.processInfo.systemUptime) * 1000))
            do {
                let raw = try await engine.evaluate(view, Self.readyScript(url: url, timeoutMs: min(remaining, 30000)))
                guard let raw, let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                      let state = object["state"] as? String else {
                    problem = "unreadable renderer response"
                    try await Task.sleep(for: .milliseconds(50))
                    continue
                }
                if state == "error" { throw RenderFailure(message: object["message"] as? String ?? "The sheet failed to render.") }
                if state == "ready" {
                    guard let x = (object["x"] as? NSNumber)?.doubleValue, let y = (object["y"] as? NSNumber)?.doubleValue,
                          let width = (object["width"] as? NSNumber)?.doubleValue,
                          let height = (object["height"] as? NSNumber)?.doubleValue, width >= 1, height >= 1 else {
                        throw RenderFailure(message: "The renderer reported invalid sheet bounds.")
                    }
                    if Self.grow(view, toFitWidth: x + width, height: y + height) {
                        // A portrait (or oversized) sheet exceeded the viewport; let the resize
                        // settle, then re-measure before capturing.
                        try await Task.sleep(for: .milliseconds(50))
                        continue
                    }
                    let png = try await engine.capture(view, CGRect(x: x, y: y, width: width, height: height),
                                                       scale: Double(pixelWidth) / (width * window.backingScaleFactor))
                    return try PreviewImage.png(png, pixelWidth: pixelWidth)
                }
                problem = state == "navigate" ? "navigation did not commit" : "unexpected renderer state \(state)"
            } catch let failure as RenderFailure {
                throw EditorError(failure.message)
            } catch let error as EditorError where Self.isClosingError(error) {
                // The browser (or CEF) is gone; retrying would only spin until the deadline.
                throw EditorError("The preview browser is no longer available: \(error.message)")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                problem = error.localizedDescription
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw EditorError("Timed out preparing the sheet preview: \(problem)")
    }

    /// Captures the tiles of one batch layout page (`?view=layouts&spread=…`), each a PNG
    /// `tilePixelWidth` wide keyed by the choice it renders: the layout's ID, or `"__blank__"` for the
    /// blank page a full facing sheet can split off. The hidden browser is reused like png()'s; the page
    /// draws its tiles in a four-column grid sized by the viewport, so the view only ever grows.
    func pngBatch(url: String, tilePixelWidth: Int) async throws -> PreviewBatchResult {
        await acquire()
        defer { release() }
        if closed { throw EditorError("The preview renderer is closed.") }
        if Task.isCancelled { throw CancellationError() }

        let existing = browser
        let side = PreviewBatch.viewportWidth(tilePixelWidth: tilePixelWidth, backingScale: Double(window.backingScaleFactor))
        let view: NSView
        if let existing {
            view = existing
        } else {
            guard let created = createBrowser(side: side, url: url) else {
                throw EditorError("Cannot create the preview browser.")
            }
            guard let content = window.contentView else {
                // Nobody would ever own the created browser; close it instead of leaking it.
                IFCloseBrowser(created)
                throw EditorError("Cannot create the preview browser.")
            }
            created.alphaValue = 0.01
            content.addSubview(created, positioned: .below, relativeTo: content.subviews.first)
            browser = created
            view = created
        }
        if Self.grow(view, toFitWidth: side, height: side) {
            try await Task.sleep(for: .milliseconds(50))
        }
        if existing != nil { try await load(url, in: view) }

        let deadline = ProcessInfo.processInfo.systemUptime + 60
        var problem = "the renderer did not respond"
        while ProcessInfo.processInfo.systemUptime < deadline {
            if closed || Task.isCancelled { throw EditorError("The preview renderer was closed.") }
            let remaining = max(500, Int((deadline - ProcessInfo.processInfo.systemUptime) * 1000))
            do {
                let raw = try await engine.evaluate(view, PreviewBatch.readyScript(url: url, timeoutMs: min(remaining, 30000)))
                switch PreviewBatch.answer(raw) {
                case .failed(let message):
                    throw RenderFailure(message: message)
                case .ready(let tiles, let targets):
                    // The page clips at its viewport (Chromium captures only the visible viewport), so grow
                    // the view until every tile is inside it. Growth does not move the grid — nothing in the
                    // batch page observes resizes — it only reveals more of it, but the tiles are measured
                    // again anyway so the capture always matches what is drawn now.
                    let content = tiles.reduce(CGRect.null) { $0.union($1.rect) }
                    if Self.grow(view, toFitWidth: content.maxX, height: content.maxY) {
                        try await Task.sleep(for: .milliseconds(50))
                        continue
                    }
                    let pngs = try await captureTiles(tiles, in: view, tilePixelWidth: tilePixelWidth)
                    return PreviewBatchResult(pngs: pngs, targets: targets)
                case .rendering:
                    problem = "the layout previews are still rendering"
                }
            } catch let failure as RenderFailure {
                throw EditorError(failure.message)
            } catch let error as EditorError where Self.isClosingError(error) {
                // The browser (or CEF) is gone; retrying would only spin until the deadline.
                throw EditorError("The preview browser is no longer available: \(error.message)")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                problem = error.localizedDescription
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw EditorError("Timed out preparing the layout previews: \(problem)")
    }

    /// Captures each measured tile as a PNG `tilePixelWidth` wide, keyed by the choice it renders (its
    /// layout ID, or `"__blank__"`). Cancellation and close land between tiles, so a batch a spread
    /// switch has already superseded stops mid-way instead of capturing the rest.
    private func captureTiles(_ tiles: [PreviewTile], in view: NSView, tilePixelWidth: Int) async throws -> [String: Data] {
        var pngs: [String: Data] = [:]
        for tile in tiles {
            if closed { throw EditorError("The preview renderer was closed.") }
            try Task.checkCancellation()
            let scale = Double(tilePixelWidth) / (tile.rect.width * Double(window.backingScaleFactor))
            let png = try await engine.capture(view, tile.rect, scale: scale)
            pngs[tile.id] = try PreviewImage.png(png, pixelWidth: tilePixelWidth)
        }
        return pngs
    }

    func close() async {
        // Without the mutex: an in-flight png() observes `closed` on its next loop tick and stops,
        // so close() never waits for a render that should be abandoned anyway.
        closed = true
        if let browser { IFCloseBrowser(browser) }
        browser = nil
    }

    /// Grows the hidden browser view so its CSS viewport covers `width` × `height` points. Returns whether
    /// the frame changed; the container autoresizes Chromium's view to match. Only ever grows.
    private static func grow(_ view: NSView, toFitWidth width: CGFloat, height: CGFloat) -> Bool {
        let bounds = view.bounds
        let newWidth = max(bounds.width, width)
        let newHeight = max(bounds.height, height)
        guard newWidth > bounds.width + 0.5 || newHeight > bounds.height + 0.5 else { return false }
        var frame = view.frame
        frame.size.width = newWidth
        frame.size.height = newHeight
        view.frame = frame
        return true
    }

    /// Errors that mean the hidden browser or CEF is gone for good; "not ready" during browser creation
    /// is deliberately absent because it is a normal transient state.
    private static let closingMessages: Set<String> = [
        "The embedded browser closed.",
        "The embedded browser is closing.",
        "CEF is not running.",
    ]

    private static func isClosingError(_ error: EditorError) -> Bool {
        closingMessages.contains(error.message)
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

    /// Waits until the page shows `url`'s sheet with fonts and images decoded, and returns its bounds.
    private static func readyScript(url: String, timeoutMs: Int) -> String {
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
          return JSON.stringify({ state: 'ready', x: rect.left, y: rect.top, width: rect.width, height: rect.height });
        })()
        """
    }
}
