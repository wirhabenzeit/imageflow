import CoreGraphics
import Foundation
import ImageFlowPageChannel
import ImageIO
import UniformTypeIdentifiers

/// Pictures the sheets of a book and its layouts. Nothing here knows which browser draws them (`HiddenPagePreviewRenderer`).
@MainActor
public protocol PreviewRenderer: AnyObject, Sendable {
    /// The sheet a render URL (`/render/<revision>?view=sheet&spread=…`) shows, as a PNG `pixelWidth` wide. A sheet is
    /// ready before the pictures its template draws (`<RenderedImage>`, a map from network tiles, say) are:
    /// `waitForPictures` pictures it once they are done, or their time is up.
    func sheet(url: String, pixelWidth: Int, waitForPictures: Bool) async throws -> SheetPreview
    /// A part of such a sheet, given in parts of it from its top left, as sharp as in a picture of the whole sheet `pixelWidth` wide. Waits for the
    /// pictures that the template draws, and is nil where one is missing: the preview may have it from before. The part it gives is that of the image, which has whole pixels of the sheet.
    func detail(url: String, part: CGRect, pixelWidth: CGFloat) async throws -> (image: CGImage, part: CGRect)?
    /// Has the page show the sheet, so that a detail of it `width` pixels wide comes soon.
    func prepareDetail(url: String, width: CGFloat) async throws
    /// Captures multiple layout preview tiles from one batch render URL, keyed by each tile's choice
    /// ID: the layout's ID, or `"__blank__"` for the blank page a full facing sheet can split off.
    /// Without `waitForPictures`, a picture the template draws (a map) that is not kept
    /// from before is left out, and the result says so (`isOwed`). A batch whose task is cancelled ends soon.
    func pngBatch(url: String, tilePixelWidth: Int, waitForPictures: Bool) async throws -> PreviewBatchResult
    /// Returns when a batch that is drawn may be pictured.
    var beforePictured: (@MainActor () async -> Void)? { get set }
    func close() async
}

public struct SheetPreview: Sendable {
    /// What became of the pictures the sheet's template draws.
    public enum Pictures: String, Sendable {
        /// All drawn, or the sheet has none.
        case drawn
        /// Some were still being drawn: the image lacks them.
        case drawing
        /// Some could not be drawn, as with no network: the image shows that, and another attempt may not.
        case failed
    }

    public let png: Data
    public let pictures: Pictures
    /// What the time went into, for the log.
    public var times = ""
    /// Where a drop on the sheet can land, where the renderer says so.
    public var places: SheetPlaces?

    public init(png: Data, pictures: Pictures, times: String = "", places: SheetPlaces? = nil) { (self.png, self.pictures, self.times, self.places) = (png, pictures, times, places) }
}

public enum PreviewImage {
    /// Reads the pixel width and height directly from a PNG's 24-byte IHDR header without decoding the image.
    public static func pngDimensions(_ data: Data) -> CGSize? {
        guard data.count >= 24 else { return nil }
        return data.withUnsafeBytes { raw -> CGSize? in
            guard let b = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            // PNG signature (8 bytes) + IHDR length (4 bytes, 13) + "IHDR" (4 bytes) + width (4) + height (4).
            guard b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47,
                  b[4] == 0x0D, b[5] == 0x0A, b[6] == 0x1A, b[7] == 0x0A,
                  b[12] == 0x49, b[13] == 0x48, b[14] == 0x44, b[15] == 0x52 else { return nil }
            let w = (UInt32(b[16]) << 24) | (UInt32(b[17]) << 16) | (UInt32(b[18]) << 8) | UInt32(b[19])
            let h = (UInt32(b[20]) << 24) | (UInt32(b[21]) << 16) | (UInt32(b[22]) << 8) | UInt32(b[23])
            guard w > 0, h > 0 else { return nil }
            return CGSize(width: Int(w), height: Int(h))
        }
    }

    /// The same of a file, of which no more is read than that. Nil where there is no PNG.
    static func pngDimensions(at file: URL) -> CGSize? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 24)).flatMap { $0 }.flatMap(pngDimensions)
    }

    /// Scales a PNG to `pixelWidth`, keeping its aspect ratio. Returns the data unchanged if it already fits.
    public static func png(_ data: Data, pixelWidth: Int) throws -> Data {
        if let size = pngDimensions(data), Int(size.width) == pixelWidth { return data }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw EditorError("The snapshot was not a PNG image.")
        }
        if image.width == pixelWidth { return data }
        return try png(image, pixelWidth: pixelWidth)
    }

    /// Scales (or copies) an image into a tightly backed `CGImage` whose longest edge is at most `maxEdge`
    /// (and never upscales beyond the source image's own width), keeping its aspect ratio.
    public static func tile(_ image: CGImage, maxEdge: Int) throws -> CGImage {
        let longest = max(image.width, image.height)
        let targetWidth: Int
        if longest <= maxEdge {
            targetWidth = image.width
        } else {
            targetWidth = max(1, Int((Double(image.width) * Double(maxEdge) / Double(longest)).rounded()))
        }
        return try resized(image, pixelWidth: targetWidth)
    }

    /// Scales (or copies) an image into a tightly backed `CGImage` `pixelWidth` wide, keeping its aspect ratio.
    /// Always draws into a fresh context so a `CGImage.cropping(to:)` slice never retains the full capture buffer.
    public static func resized(_ image: CGImage, pixelWidth: Int) throws -> CGImage {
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
    public static func png(_ image: CGImage, pixelWidth: Int) throws -> Data {
        let resized = try self.resized(image, pixelWidth: pixelWidth)
        let png = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else { throw EditorError("Could not encode the preview image.") }
        CGImageDestinationAddImage(file, resized, nil)
        guard CGImageDestinationFinalize(file) else { throw EditorError("Could not encode the preview image.") }
        return png as Data
    }

    public static func jsonLiteral(_ value: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [value])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }
}

/// One tile of a batch layout preview page: the choice the tile renders (the `spread` the page's
/// reported geometry names it by — a layout definition, or `"__blank__"` for the blank-page stand-in)
/// and the rectangle the choice's sheet occupies, in CSS pixels.
struct PreviewTile: Equatable, Sendable {
    let id: String
    let rect: CGRect
}

/// What one batch layout preview capture produces: each choice's picture.
public struct PreviewBatchResult: Sendable {
    public let images: [String: CGImage]
    /// Some tiles lack a picture that their template draws.
    public var isOwed = false
    /// What the page spent its time on, for the log.
    public var times = ""
}

/// What a batch page says of itself: its size, and whether pictures are missing.
struct PreviewBatchPage: Sendable {
    let size: CGSize, isOwed: Bool, times: String
}

/// The strip of colours that a batch page paints just below its tiles (src/capture-sentinel.ts). A picture of the page with the strip of
/// this very batch was painted after its tiles were placed: on a page that is used again, one without it may show the tiles of another sheet.
public struct PreviewSentinel: Sendable {
    public static let cell = 8.0, cells = 3, height = 4.0
    private let first: [Int]

    public init() { first = (0..<3).map { _ in Bool.random() ? Int.random(in: 40...99) : 255 - Int.random(in: 40...99) } }
    private var second: [Int] { first.map { 255 - $0 } }

    /// As the page is told of it, which marks what it draws with it.
    public var text: String { [first, second].map { $0.map { String(format: "%02x", $0) }.joined() }.joined(separator: "-") }

    /// `url` with this strip.
    public func address(_ url: String, restoredOnly: Bool) -> String {
        guard var parts = URLComponents(string: url) else { return url }
        var items = (parts.percentEncodedQueryItems ?? []).filter { $0.name != "sentinel" && $0.name != "pictures" }
        items.append(URLQueryItem(name: "sentinel", value: text))
        if restoredOnly { items.append(URLQueryItem(name: "pictures", value: "restored")) }
        parts.percentEncodedQueryItems = items
        return parts.string ?? url
    }

    /// Whether the strip is at `place` of the image, in pixels (`sentinelMatches`).
    public func isIn(_ image: CGImage, at place: CGRect) -> Bool {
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

/// Capturing a batch layout preview page (`/render/<revision>?view=layouts&spread=…`): the script that waits for every choice's tile to be rendered and reports where
/// each landed, and the answer it returns. One batch page holds one container per choice —
/// `.if-spread-container[data-spread="<choice id>"]`, ImageFlow's blank-page stand-in included as
/// `"__blank__"` — each drawing the sheet it renders (`.if-sheet`, or `.if-cover-sheet` on the cover's
/// layouts page); the page reports the laid-out rectangles as `window.imageflowLayoutGeometry.sheets`
/// (`{ spread, x, y, width, height }`, each entry's `spread` naming the choice) and its state as
/// `window.imageflowRenderStatus`.
enum PreviewBatch {
    /// The outcome of one ready-script poll.
    enum Answer {
        /// Every tile rendered with fonts and images settled, at the measured rectangles.
        case ready([PreviewTile], PreviewBatchPage)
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
        let size = CGSize(width: (object["width"] as? NSNumber)?.doubleValue ?? 0, height: (object["height"] as? NSNumber)?.doubleValue ?? 0)
        return .ready(tiles, PreviewBatchPage(size: size, isOwed: object["owed"] as? Bool == true, times: object["times"] as? String ?? ""))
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
          const marks = performance.getEntriesByType('mark').filter(({ name }) => name.startsWith('tiles.'));
          const start = marks.find(({ name }) => name === 'tiles.start')?.startTime ?? 0;
          const times = marks.map(({ name, startTime }) => name.slice(6) + ' ' + Math.round(startTime - start)).join(', ');
          return JSON.stringify({ state: 'ready', tiles: found, times, width: page.width, height: page.height,
            owed: !!document.querySelector('.if-rendered-image[data-rendered="pending"]') });
        })()
        """
    }
}
