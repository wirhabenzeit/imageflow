import AppKit

struct EditorError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Answers a request of the editor's page or its frames; nil refuses it.
typealias EditorAnswer = @Sendable (_ url: String, _ upload: HiddenPageUpload?) async -> HiddenPageResponse?

/// The embedded browser that runs the React editor over the selected sheet and renders sheet previews.
/// build.sh compiles exactly one implementation: CEFEngine (default) or WebKitEngine (`--webkit`), and each
/// defines `makeEditorEngine()`.
@MainActor
protocol EditorEngine: AnyObject {
    var name: String { get }
    /// Whether a click on a sheet's preview can be replayed into the editor once it is ready.
    var forwardsClicks: Bool { get }
    /// Called once before `NSApplication.shared` is first used. Throws why the engine cannot run.
    func start() throws
    /// The editor at `url`, whose render frames come from the origin of `renderURL`. Like every view the engines
    /// make, it navigates only where `NavigationRule` allows and opens no popups or downloads. `channel` becomes the way
    /// to its page and back; closing it when the view closes is the caller's. `sites`: its pages load nothing but what the app serves and these
    /// (`EditorRequestRule`); nil leaves that to the pages' own security policies. `server` answers https://editor and
    /// https://render, off the main thread; nil where a service listens at `url`.
    func makeEditorView(frame: NSRect, url: String, renderURL: String?, sites: ReachableSites?, channel: PageChannel, server: EditorAnswer?) -> NSView?
    /// Takes an editor view `makeEditorView` made out of the window and closes its browser; the page is gone with it.
    func closeEditorView(_ view: NSView)
    /// A left click at a point in the view's top-left coordinates.
    func click(_ view: NSView, at point: CGPoint)
    /// Evaluates a JavaScript expression (awaiting a promise) and returns its string value, or JSON for others.
    func evaluate(_ view: NSView, _ expression: String) async throws -> String?
    /// A PNG of the live sheet, whose iframe covers `rect` (CSS pixels) of the editor view.
    func captureLiveSheet(_ view: NSView, rect: CGRect) async throws -> Data
    /// A renderer for full-resolution previews, whose pages get what they load from `source`.
    func makePreviewRenderer(window: NSWindow, source: PreviewSource) async throws -> PreviewRenderer
    /// Takes the session cookie of a book whose servers stop out of any store that outlives the book's views.
    func removeSessionCookie(base: URL, name: String)
    func stop()
    /// Gives every frame the page has now the means to call the app, which only the page has otherwise. For checks.
    func exposeChannelToFrames(_ view: NSView)
}

/// Where the pages that draw previews get what they load.
@MainActor
protocol PreviewSource: AnyObject {
    /// Where they are opened; nil without an engine that has hidden pages.
    var pages: HiddenPageHost? { get }
    /// The page is about to show the render at `url`: its address there, and the sites it may reach.
    func prepare(_ page: String, _ url: String) async throws -> (url: String, network: [String])
    func load(_ page: String, _ url: String, _ upload: HiddenPageUpload?) async throws -> HiddenPageResponse
    /// What answers in place of `load`, where that needs nothing of the main thread.
    var answer: HiddenPageAnswer? { get }
    /// The page is closed, or never was.
    func release(_ page: String)
    /// For an engine that loads renders from where the editor's page is: the session the render origin requires.
    var session: (base: URL, cookieName: String, secret: String)? { get }
}

@MainActor
protocol PreviewRenderer: AnyObject {
    /// The sheet a render URL (`/render/<revision>?view=sheet&spread=…`) shows, as a PNG `pixelWidth` wide. A sheet is
    /// ready before the pictures its template draws (`<RenderedImage>`, a map from network tiles, say) are:
    /// `waitForPictures` pictures it once they are done, or their time is up.
    func sheet(url: String, pixelWidth: Int, waitForPictures: Bool) async throws -> SheetPreview
    /// Captures multiple layout preview tiles from one batch render URL, keyed by each tile's choice
    /// ID: the layout's ID, or `"__blank__"` for the blank page a full facing sheet can split off, together
    /// with the marked text targets the layouts draw. Without `waitForPictures`, a picture the template draws (a map) that is not kept
    /// from before is left out, and the result says so (`isOwed`), where the engine can do that. A batch whose task is cancelled ends soon.
    func pngBatch(url: String, tilePixelWidth: Int, waitForPictures: Bool) async throws -> PreviewBatchResult
    /// Returns when a batch that is drawn may be pictured.
    var beforePictured: (@MainActor () async -> Void)? { get set }
    func close() async
}

struct SheetPreview {
    /// What became of the pictures the sheet's template draws.
    enum Pictures: String {
        /// All drawn, or the sheet has none.
        case drawn
        /// Some were still being drawn: the image lacks them.
        case drawing
        /// Some could not be drawn, as with no network: the image shows that, and another attempt may not.
        case failed
    }

    let png: Data
    let pictures: Pictures
    /// What the time went into, for the log.
    var times = ""
    /// Where a drop on the sheet can land, where the renderer says so.
    var places: SheetPlaces?
}

enum PreviewImage {
    /// Scales a PNG to `pixelWidth`, keeping its aspect ratio. Returns the data unchanged if it already fits.
    static func png(_ data: Data, pixelWidth: Int) throws -> Data {
        guard let source = NSBitmapImageRep(data: data), let image = source.cgImage else {
            throw EditorError("The snapshot was not a PNG image.")
        }
        if image.width == pixelWidth { return data }
        return try png(image, pixelWidth: pixelWidth)
    }

    /// Scales (or copies) an image into a tightly backed `CGImage` `pixelWidth` wide, keeping its aspect ratio.
    /// Always draws into a fresh context so a `CGImage.cropping(to:)` slice never retains the full capture buffer.
    static func resized(_ image: CGImage, pixelWidth: Int) throws -> CGImage {
        let height = max(1, Int((Double(pixelWidth) * Double(image.height) / Double(image.width)).rounded()))
        // Some image color spaces (for example HDR/HLG) are not valid for a plain 8-bit RGBA
        // context; fall back to sRGB if creation fails with the image's own space.
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        var context: CGContext?
        if let space = image.colorSpace {
            context = CGContext(data: nil, width: pixelWidth, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: space, bitmapInfo: bitmapInfo)
        }
        if context == nil, let sRGB = CGColorSpace(name: CGColorSpace.sRGB) {
            context = CGContext(data: nil, width: pixelWidth, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: sRGB, bitmapInfo: bitmapInfo)
        }
        guard let context else {
            throw EditorError("Could not resize the preview image.")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: pixelWidth, height: height))
        guard let resized = context.makeImage() else {
            throw EditorError("Could not resize the preview image.")
        }
        return resized
    }

    /// An image as a PNG `pixelWidth` wide, keeping its aspect ratio.
    static func png(_ image: CGImage, pixelWidth: Int) throws -> Data {
        let resized = try self.resized(image, pixelWidth: pixelWidth)
        guard let png = NSBitmapImageRep(cgImage: resized).representation(using: .png, properties: [:]) else {
            throw EditorError("Could not encode the preview image.")
        }
        return png
    }

    static func jsonLiteral(_ value: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [value])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }
}

/// One tile of a batch layout preview page: the choice the tile renders (the `spread` the page's
/// reported geometry names it by — a layout definition, or `"__blank__"` for the blank-page stand-in)
/// and the rectangle the choice's sheet occupies, in CSS pixels.
struct PreviewTile: Equatable {
    let id: String
    let rect: CGRect
}

/// One standalone marked text a layout draws on the page, as the layout preview geometry reports it:
/// the layout choice it belongs to, the fields it edits, its page on a split sheet, its occurrence and
/// its position on the page (for reading order). Box and element targets are not text rows, so only
/// targets without an owner are sent.
struct LayoutPreviewTarget: Equatable {
    let spread: String
    let edits: [String]
    let page: String?
    let occurrence: Int
    let x: Double
    let y: Double
}

/// What one batch layout preview capture produces: each choice's PNG (or already-decoded CGImage), and the text targets of every
/// layout the page rendered.
struct PreviewBatchResult {
    let pngs: [String: Data]
    var images: [String: CGImage]? = nil
    let targets: [LayoutPreviewTarget]
    /// Some tiles lack a picture that their template draws.
    var isOwed = false
    /// What the page spent its time on, for the log.
    var times = ""
}

/// What a batch page says of itself: its size, and whether pictures are missing.
struct PreviewBatchPage {
    let size: CGSize, isOwed: Bool, times: String
}

/// The strip of colours that a batch page paints just below its tiles (src/capture-sentinel.ts). A picture of the page with the strip of
/// this very batch was painted after its tiles were placed: on a page that is used again, one without it may show the tiles of another sheet.
struct PreviewSentinel {
    static let cell = 8.0, cells = 3, height = 4.0
    private let first: [Int]

    init() { first = (0..<3).map { _ in Bool.random() ? Int.random(in: 40...99) : 255 - Int.random(in: 40...99) } }
    private var second: [Int] { first.map { 255 - $0 } }

    /// As the page is told of it, which marks what it draws with it.
    var text: String { [first, second].map { $0.map { String(format: "%02x", $0) }.joined() }.joined(separator: "-") }

    /// `url` with this strip.
    func address(_ url: String, restoredOnly: Bool) -> String {
        guard var parts = URLComponents(string: url) else { return url }
        var items = (parts.percentEncodedQueryItems ?? []).filter { $0.name != "sentinel" && $0.name != "pictures" }
        items.append(URLQueryItem(name: "sentinel", value: text))
        if restoredOnly { items.append(URLQueryItem(name: "pictures", value: "restored")) }
        parts.percentEncodedQueryItems = items
        return parts.string ?? url
    }

    /// Whether the strip is at `place` of the image, in pixels (`sentinelMatches`).
    func isIn(_ image: CGImage, at place: CGRect) -> Bool {
        guard let strip = image.cropping(to: place), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: strip.width, height: strip.height, bitsPerComponent: 8, bytesPerRow: strip.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(strip, in: CGRect(x: 0, y: 0, width: strip.width, height: strip.height))
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        let colors = (0..<Self.cells).map { cell -> [Int] in
            let x = min(strip.width - 1, strip.width * (2 * cell + 1) / (2 * Self.cells)), at = (strip.height / 2 * strip.width + x) * 4
            return (0..<3).map { Int(bytes[at + $0]) }
        }
        func near(_ a: [Int], _ b: [Int], _ tolerance: Int) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= tolerance } }
        return near(colors[0], colors[2], 24) && near(colors[0], first, 64) && near(colors[1], second, 64)
    }
}

/// Capturing a batch layout preview page (`/render/<revision>?view=layouts&spread=…`), shared by the CEF
/// and WebKit renderers: the script that waits for every choice's tile to be rendered and reports where
/// each landed, and the answer it returns. One batch page holds one container per choice —
/// `.if-spread-container[data-spread="<choice id>"]`, ImageFlow's blank-page stand-in included as
/// `"__blank__"` — each drawing the sheet it renders (`.if-sheet`, or `.if-cover-sheet` on the cover's
/// layouts page); the page reports the laid-out rectangles as `window.imageflowLayoutGeometry.sheets`
/// (`{ spread, x, y, width, height }`, each entry's `spread` naming the choice) and its state as
/// `window.imageflowRenderStatus`.
enum PreviewBatch {
    /// The outcome of one ready-script poll.
    enum Answer {
        /// Every tile rendered with fonts and images settled, at the measured rectangles, with the layouts'
        /// standalone marked text targets.
        case ready([PreviewTile], [LayoutPreviewTarget], PreviewBatchPage)
        /// The page reported a render failure.
        case failed(String)
        /// Still rendering, or still navigating to the asked URL; poll again.
        case rendering
    }

    /// Parses the ready script's JSON answer, which is one of `{ state: 'ready', tiles: […] }`,
    /// `{ state: 'error', message }` or `{ state: 'navigate', href }` — or not JSON at all while the
    /// browser is still loading the page.
    static func answer(_ raw: String?) -> Answer {
        guard let raw, let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let state = object["state"] as? String else { return .rendering }
        if state == "error" {
            return .failed(object["message"] as? String ?? "The layout previews failed to render.")
        }
        guard state == "ready", let list = object["tiles"] as? [[String: Any]] else { return .rendering }
        var tiles: [PreviewTile] = []
        for entry in list {
            guard let id = entry["id"] as? String, !id.isEmpty,
                  let x = (entry["x"] as? NSNumber)?.doubleValue, let y = (entry["y"] as? NSNumber)?.doubleValue,
                  let width = (entry["width"] as? NSNumber)?.doubleValue,
                  let height = (entry["height"] as? NSNumber)?.doubleValue,
                  x.isFinite, y.isFinite, width.isFinite, height.isFinite,
                  width >= 1, height >= 1 else { continue }
            tiles.append(PreviewTile(id: id, rect: CGRect(x: x, y: y, width: width, height: height)))
        }
        guard !tiles.isEmpty else { return .rendering }
        var targets: [LayoutPreviewTarget] = []
        if let list = object["targets"] as? [[String: Any]] {
            for entry in list {
                guard let spread = entry["spread"] as? String, !spread.isEmpty,
                      let edits = entry["edits"] as? [String], !edits.isEmpty,
                      !edits.contains(where: { $0.isEmpty }) else { continue }
                let page = entry["page"] as? String
                if let page, page != "left" && page != "right" { continue }
                let occurrence = (entry["occurrence"] as? NSNumber)?.intValue ?? 0
                let x = (entry["x"] as? NSNumber)?.doubleValue ?? 0
                let y = (entry["y"] as? NSNumber)?.doubleValue ?? 0
                guard x.isFinite, y.isFinite else { continue }
                targets.append(LayoutPreviewTarget(spread: spread, edits: edits, page: page,
                                                   occurrence: occurrence, x: x, y: y))
            }
        }
        let size = CGSize(width: (object["width"] as? NSNumber)?.doubleValue ?? 0, height: (object["height"] as? NSNumber)?.doubleValue ?? 0)
        return .ready(tiles, targets, PreviewBatchPage(size: size, isOwed: object["owed"] as? Bool == true, times: object["times"] as? String ?? ""))
    }

    /// The viewport width a batch starts at. The layout page lays its previews out in a four-column grid
    /// (`bookLayout.layouts` in src/desktop.ts), so this width draws each one-page tile about
    /// `tilePixelWidth` device pixels wide; growth aside, a capture is a mild resample at worst.
    static func viewportWidth(tilePixelWidth: Int, backingScale: Double) -> CGFloat {
        let column = CGFloat(max(1, tilePixelWidth)) / max(1, CGFloat(backingScale))
        return max(640, (column * 4 + 64).rounded())
    }

    /// Waits until the batch page at `url` has rendered every choice — the page publishes
    /// `window.imageflowRenderStatus` 'ready' once its grid is laid out, and by then every choice's
    /// container (`.if-spread-container[data-spread]`, the blank page's `"__blank__"` stand-in included)
    /// holds the sheet it draws (`.if-sheet`, or `.if-cover-sheet` on the cover's layouts page) — then
    /// waits for fonts and images like a sheet render does, and reads every choice's fitted rectangle
    /// `{ id, x, y, width, height }` from the geometry the page reports: each entry of
    /// `window.imageflowLayoutGeometry.sheets` is `{ spread, x, y, width, height }`, the `spread` naming
    /// the choice whose tile the sheet is. A poll that outlives `timeoutMs` answers
    /// `{ state: 'pending' }` — still rendering, not a failure — so the caller's own deadline decides
    /// when a slow batch gives up; `timeoutMs` only bounds one evaluation.
    ///
    /// `reusing`: the page shows another batch, and draws this one without being loaded again (`imageflowRunPanelBatch` of src/render.tsx, which
    /// the Electron app's captures use), unless the book's template is another one. `isPainted`: the page's strip of colours tells whether
    /// it is painted, so the script does not wait for that.
    static func readyScript(url: String, timeoutMs: Int, reusing: Bool = false, isPainted: Bool = false) -> String {
        """
        (async () => {
          const expected = new URL(\(PreviewImage.jsonLiteral(url)));
          if (\(reusing)) {
            performance.clearMarks();
            performance.mark('tiles.start');
            const run = window.imageflowRunPanelBatch;
            if (!run || location.origin !== expected.origin) return JSON.stringify({ state: 'navigate', href: location.href });
            let book, revision;
            if (location.pathname !== expected.pathname) {
              const response = await fetch(expected.pathname + '/data');
              if (!response.ok) return JSON.stringify({ state: 'navigate', href: location.href });
              book = await response.json();
              if (new URL('./', book.template.script).href !== document.baseURI) return JSON.stringify({ state: 'navigate', href: location.href });
              revision = expected.pathname.split('/').pop();
              performance.mark('tiles.data');
            }
            const { status } = await run(expected.search, book, revision);
            // Stopped, or another batch came.
            if (!window.imageflowRenderStatus) return JSON.stringify({ state: 'stopped', message: status.message });
          }
          const here = new URL(location.href);
          if (here.origin !== expected.origin || here.pathname !== expected.pathname ||
              here.searchParams.get('view') !== expected.searchParams.get('view') ||
              here.searchParams.get('spread') !== expected.searchParams.get('spread') ||
              here.searchParams.get('page') !== expected.searchParams.get('page')) {
            return JSON.stringify({ state: 'navigate', href: here.href });
          }
          const deadline = Date.now() + \(timeoutMs);
          let ready = false;
          // One container per choice, keyed by data-spread — the blank page's stand-in carries only
          // that — each holding the sheet it draws: .if-sheet, or .if-cover-sheet on the cover's page.
          const choices = () => [...document.querySelectorAll('.if-view-layouts .if-spread-container[data-spread]')]
            .filter((node) => !node.closest('[hidden]'));
          const sheetOf = (node) => node.querySelector('.if-sheet, .if-cover-sheet');
          const sheetsDrawn = () => choices().every((node) => {
            const sheet = sheetOf(node);
            if (!sheet) return false;
            const rect = sheet.getBoundingClientRect();
            return rect.width > 0 && rect.height > 0;
          });
          while (Date.now() < deadline) {
            const status = window.imageflowRenderStatus;
            if (status) {
              if (status.state === 'error') return JSON.stringify({ state: 'error', message: String(status.message ?? 'unknown render error') });
              if (status.state === 'ready' && sheetsDrawn()) { ready = true; break; }
            }
            await new Promise((resolve) => setTimeout(resolve, 10));
          }
          if (!ready) return JSON.stringify({ state: 'pending' });
          await document.fonts.ready;
          const images = \(isPainted) ? [] : [...document.images];
          await Promise.all(images.map((image) => image.complete ? Promise.resolve() : new Promise((resolve) => {
            image.addEventListener('load', resolve, { once: true });
            image.addEventListener('error', resolve, { once: true });
          })));
          await Promise.all(images.map((image) => typeof image.decode === 'function' ? image.decode().catch(() => {}) : Promise.resolve()));
          if (!\(isPainted)) await new Promise((resolve) => {
            let settled = false;
            const finish = () => { if (settled) return; settled = true; clearTimeout(timer); resolve(); };
            const timer = setTimeout(finish, 250);
            requestAnimationFrame(() => requestAnimationFrame(finish));
          });
          // The page measured its sheets at rest before it said ready (window.imageflowLayoutGeometry);
          // every entry's spread names the choice whose tile that sheet is. A rectangle that is not
          // finite, or leaves the page the geometry itself reports, is a broken render, not a tile.
          const geometry = window.imageflowLayoutGeometry;
          const page = geometry && Number.isFinite(Number(geometry.width)) && Number.isFinite(Number(geometry.height))
            ? { width: Number(geometry.width), height: Number(geometry.height) } : undefined;
          const reported = page && Array.isArray(geometry.sheets) ? geometry.sheets : [];
          const found = reported.map((sheet) => ({ id: String(sheet.spread ?? ''), x: Number(sheet.x), y: Number(sheet.y),
            width: Number(sheet.width), height: Number(sheet.height) }))
            .filter((tile) => tile.id && [tile.x, tile.y, tile.width, tile.height].every(Number.isFinite) &&
              tile.x >= 0 && tile.y >= 0 && tile.width >= 1 && tile.height >= 1 &&
              tile.x + tile.width <= page.width + 1 && tile.y + tile.height <= page.height + 1);
          if (!found.length) return JSON.stringify({ state: 'error', message: 'The rendered layouts are not visible.' });
          const targets = (page && Array.isArray(geometry.targets) ? geometry.targets : [])
            .filter((target) => target && !target.owner && Array.isArray(target.edits) && target.edits.length)
            .map((target) => ({
              spread: String(target.spread ?? ''),
              edits: target.edits.map((edit) => String(edit)),
              page: target.page === 'left' || target.page === 'right' ? target.page : null,
              occurrence: Number.isFinite(Number(target.occurrence)) ? Number(target.occurrence) : 0,
              x: Number(target.x) || 0, y: Number(target.y) || 0,
            }))
            .filter((target) => target.spread && target.edits.length);
          const marks = performance.getEntriesByType('mark').filter(({ name }) => name.startsWith('tiles.'));
          const start = marks.find(({ name }) => name === 'tiles.start')?.startTime ?? 0;
          const times = marks.map(({ name, startTime }) => name.slice(6) + ' ' + Math.round(startTime - start)).join(', ');
          return JSON.stringify({ state: 'ready', tiles: found, targets, times, width: page.width, height: page.height,
            owed: !!document.querySelector('.if-rendered-image[data-rendered="pending"]') });
        })()
        """
    }
}

/// Captures the live editor's sheet when an edit session ends, so the canvas shows the saved revision without
/// rendering it again. Editor overlays are hidden while the capture is taken.
enum LiveSheetSnapshot {
    private static let hideID = "imageflow-native-sheet-snapshot-hide"

    @MainActor
    static func capture(_ view: NSView, engine: EditorEngine, revision: String?, spread: String?) async throws -> SheetPreview {
        let hide = PreviewImage.jsonLiteral(hideID)
        let prepare = """
        (async () => {
          const expectedRevision = \(PreviewImage.jsonLiteral(revision ?? ""));
          const expectedSpread = \(PreviewImage.jsonLiteral(spread ?? ""));
          const deadline = Date.now() + 10000;
          const raf = () => new Promise((resolve) => {
            let settled = false;
            const finish = () => { if (settled) return; settled = true; clearTimeout(timer); resolve(); };
            const timer = setTimeout(finish, 120);
            requestAnimationFrame(finish);
          });
          let frame = null;
          for (;;) {
            frame = [...document.querySelectorAll('iframe.canvas-live-frame')].find((node) => {
              const sheet = node.closest('.canvas-sheet');
              if (!sheet) return false;
              const style = getComputedStyle(sheet);
              if (style.display === 'none' || style.visibility === 'hidden') return false;
              if (!node.hasAttribute('data-current') || !node.hasAttribute('data-ready')) return false;
              if (expectedRevision && node.dataset.revision !== expectedRevision) return false;
              if (expectedSpread && node.dataset.spread !== expectedSpread) return false;
              const rect = node.getBoundingClientRect();
              return rect.width > 0 && rect.height > 0;
            });
            if (frame) break;
            if (Date.now() >= deadline) return JSON.stringify({ ok: false, reason: 'live sheet iframe not ready' });
            await raf();
          }
          let style = document.getElementById(\(hide));
          if (!style) {
            style = document.createElement('style');
            style.id = \(hide);
            (document.head || document.documentElement).appendChild(style);
          }
          style.textContent = `
            .inline-text-editor, .inline-editor-bar, .crop-editor, .crop-toolbar, .edit-popover,
            .item-controls.editing-bar, .element-editor, .guides, .cover-guides,
            .sheet-selection, .facing-page-selection, .active-spread-page,
            .canvas-sheet-hover, .sheet-hover { visibility: hidden !important; }
            html, body, iframe.canvas-live-frame { caret-color: transparent !important; }
          `;
          // The frame has another origin, so it is asked. One that does not answer in time may still be drawing.
          const pictures = await new Promise((resolve) => {
            const { port1, port2 } = new MessageChannel();
            const timer = setTimeout(() => { port1.close(); resolve('drawing'); }, 1000);
            port1.onmessage = ({ data }) => { clearTimeout(timer); port1.close(); resolve(data); };
            frame.contentWindow.postMessage({ type: 'sheet-pictures' }, new URL(frame.src).origin, [port2]);
          });
          await raf();
          await raf();
          const rect = frame.getBoundingClientRect();
          return JSON.stringify({ ok: true, pictures, x: rect.left, y: rect.top, width: rect.width, height: rect.height });
        })()
        """
        let restore = "(() => { document.getElementById(\(hide))?.remove(); return true; })()"
        let raw = try await engine.evaluate(view, prepare)
        guard let raw, let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              object["ok"] as? Bool == true,
              let x = (object["x"] as? NSNumber)?.doubleValue, let y = (object["y"] as? NSNumber)?.doubleValue,
              let width = (object["width"] as? NSNumber)?.doubleValue, let height = (object["height"] as? NSNumber)?.doubleValue,
              width >= 1, height >= 1 else {
            _ = try? await engine.evaluate(view, restore)
            throw EditorError("The live sheet is not ready: \(raw ?? "no result")")
        }
        do {
            let png = try await engine.captureLiveSheet(view, rect: CGRect(x: x, y: y, width: width, height: height))
            _ = try? await engine.evaluate(view, restore)
            return SheetPreview(png: png, pictures: (object["pictures"] as? String).flatMap(SheetPreview.Pictures.init) ?? .drawing)
        } catch {
            _ = try? await engine.evaluate(view, restore)
            throw EditorError("Could not capture the live sheet: \(error.localizedDescription)")
        }
    }
}
