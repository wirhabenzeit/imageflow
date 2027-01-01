import CoreGraphics
import Foundation
import ImageFlowAgentTools
import ImageFlowBook
import ImageFlowBookPages
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowPictures
import ImageIO

/// The drawings a check of an agent asks for: whole books, and images of their artwork (`withRenderedBook` and `captureBookPreview` of desktop/preview.ts).
extension SwiftPages {
    /// `other` as its pages show it, or would with another compiled template.
    func drawing(of other: BookSnapshot, fixture: Data?, template: URL?) async throws -> any DrawnBook {
        do {
            let (book, end) = try await forCheck(other, fixture: fixture, template: template)
            return Drawing(pages: self, book: book, remove: end)
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw CheckDrawingFailure(error.localizedDescription)
        }
    }

    @MainActor
    private final class Drawing: DrawnBook {
        private let pages: SwiftPages, book: PageBook, remove: () -> Void
        nonisolated let sources: Data, sourceMap: Data?
        init(pages: SwiftPages, book: PageBook, remove: @escaping () -> Void) {
            (self.pages, self.book, self.remove, sources, sourceMap) = (pages, book, remove, book.sources, book.template.bundle.files["template.js.map"])
        }
        func end() async { remove() }
        func draw(_ page: CheckPage) async throws -> CheckDrawing { try await pages.draw(page, of: book) }
    }

    /// The longest edge an image may have (`maxPreviewEdge` of src/preview.ts); the window is that large, with room below for the strip of colours.
    private static let largestEdge = 1600.0
    private static let idleMs = 120_000

    private func draw(_ page: CheckPage, of book: PageBook) async throws -> CheckDrawing {
        // One check draws several pages, and the user may have taken the trust back since the first.
        guard book.network.allSatisfy(network.contains) else { throw CheckDrawingFailure("The template of the book may not reach its sites any more. Try again.") }
        let sentinel = PreviewSentinel(), id = "agent-" + UUID().uuidString, base = server.apart.render + "/render/" + book.id
        var url = URLComponents(string: base)!
        url.queryItems = [URLQueryItem(name: "view", value: page.view)] + [("request", page.request), ("inspect", page.inspect)].compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        // A plus sign in a query is a space for the page.
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let address = page.request == nil ? url.string! : sentinel.address(url.string!, restoredOnly: false)
        guard let view = host.openView(id, url: address, network: try await prepare(id, base).network, viewport: CGSize(width: Self.largestEdge, height: Self.largestEdge + PreviewSentinel.height * 2), scale: 1,
                                       load: { [weak self] url, upload in
            guard let self else { throw CancellationError() }
            return try await self.answer(url, upload)
        }, answer: answer) else { throw CheckDrawingFailure("ImageFlow is drawing too many pages at once. Try again.") }
        jobs.insert(id)
        defer {
            jobs.remove(id)
            view.close()
        }
        try await wait(for: view)
        let status = try await said(by: view, "JSON.stringify(window.imageflowRenderStatus)"), preview = try await said(by: view, "JSON.stringify(window.imageflowPreview ?? null)")
        let drawing = { (image: Data?, problem: String?) in CheckDrawing(status: status, preview: preview == Data("null".utf8) ? nil : preview, image: image, problem: problem) }
        guard page.request != nil, let shown = try? JSONDecoder().decode(Preview.self, from: preview), shown.state == "ready", let size = shown.metadata else { return drawing(nil, nil) }
        do {
            let (image, problem) = try await image(of: page, size, on: view, sentinel)
            return drawing(image, problem)
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            return drawing(nil, "ImageFlow could not capture the rendered artwork.")
        }
    }
    private struct Preview: Decodable {
        struct Metadata: Decodable { let width: Double, height: Double, kind: String? }
        let state: String, metadata: Metadata?
    }

    private func wait(for view: HiddenView) async throws {
        do { try await view.loaded(timeout: .milliseconds(Self.idleMs)) } catch { throw try Self.failure(of: (error as? HiddenPageFailure)?.reply) }
        let started = ContinuousClock.now
        while true {
            let answer = String(decoding: try await said(by: view, Self.wait), as: UTF8.self)
            if answer == "done" { return }
            // Before anything was drawn the page counts from 1970.
            if min(Double(answer) ?? 0, (ContinuousClock.now - started) / .milliseconds(1)) > Double(Self.idleMs) { throw CheckDrawingFailure(isTimeout: true, Self.timedOut(Self.idleMs)) }
        }
    }
    private func said(by view: HiddenView, _ script: String) async throws -> Data {
        let reply = await view.evaluate(script, timeout: .milliseconds(Self.idleMs))
        guard reply.failure == nil else { throw try Self.failure(of: reply) }
        return Data((reply.value ?? "").utf8)
    }
    private static func failure(of reply: HiddenPageReply?) throws -> CheckDrawingFailure {
        try Task.checkCancellation()
        if reply?.failure == "timeout" { return CheckDrawingFailure(isTimeout: true, timedOut(idleMs)) }
        return CheckDrawingFailure("The book renderer stopped before it was ready.")
    }

    // MARK: Images

    /// The least time before each attempt, beyond a fresh frame: the pictures of a large sheet may still be put together.
    private static let waitsMs = [0, 0, 100, 250, 500, 1000, 1500, 2500]

    /// Or why there is none. Never one that may show something else than what was asked for.
    private func image(of page: CheckPage, _ size: Preview.Metadata, on view: HiddenView, _ sentinel: PreviewSentinel) async throws -> (Data?, String?) {
        let (width, height) = (size.width, size.height), long = max(width, height)
        guard width == width.rounded(), height == height.rounded(), min(width, height) >= 1, size.kind == nil ? long == Double(page.maxEdge) : long <= Double(page.maxEdge), long <= Self.largestEdge else {
            return (nil, "The rendered artwork does not fit the preview dimensions.")
        }
        var problem = "the artwork was not painted"
        _ = try await said(by: view, "document.fonts.ready.then(() => 'ready')")
        let area = CGRect(x: 0, y: 0, width: max(width, PreviewSentinel.cell * Double(PreviewSentinel.cells)), height: height + PreviewSentinel.height)
        for waitMs in Self.waitsMs {
            _ = try await said(by: view, """
                Promise.all([new Promise((done) => { requestAnimationFrame(() => requestAnimationFrame(done)); setTimeout(done, 250); }), new Promise((done) => setTimeout(done, \(waitMs)))]).then(() => 'ready')
                """)
            problem = String(decoding: try await said(by: view, Self.problem(sentinel, Int(width), Int(height))), as: UTF8.self)
            guard problem.isEmpty else { continue }
            let png = try await view.capture(area, scale: 1, timeout: .seconds(30)), isJPEG = page.isJPEG
            let image = try await Task.detached(priority: .userInitiated) { () throws -> Data? in
                guard let source = CGImageSourceCreateWithData(png as CFData, nil), let all = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
                let scale = Double(all.width) / area.width
                func place(_ rect: CGRect) -> CGRect { CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale).integral }
                guard sentinel.isIn(all, at: place(CGRect(x: 0, y: height, width: PreviewSentinel.cell * Double(PreviewSentinel.cells), height: PreviewSentinel.height))),
                      let artwork = all.cropping(to: place(CGRect(x: 0, y: 0, width: width, height: height))) else { return nil }
                return isJPEG ? try FullColorJPEG.encode(PreviewImage.resized(artwork, pixelWidth: Int(width)), quality: 90) : try PreviewImage.png(artwork, pixelWidth: Int(width))
            }.value
            if let image { return (image, nil) }
            problem = "the captured frame was painted before the artwork"
        }
        return (nil, "ImageFlow could not capture the requested artwork: \(problem). No image was returned, because it might not show what was requested. Try again.")
    }
    /// Why the artwork of this request is not what the page shows now (`artworkOnScreen`); empty when it is.
    private static func problem(_ sentinel: PreviewSentinel, _ width: Int, _ height: Int) -> String {
        """
        (() => {
          const frame = [...document.querySelectorAll('[data-preview-artwork]')].at(-1);
          if (!frame || frame.dataset.previewArtwork !== '\(sentinel.text)') return 'the artwork for this request is not in the page';
          const box = frame.getBoundingClientRect();
          if (Math.round(box.left) !== 0 || Math.round(box.top) !== 0 || Math.round(box.width) !== \(width) || Math.round(box.height) !== \(height)) return 'the artwork is not placed at the capture area';
          for (const [x, y] of [[1, 1], [\(width - 2), 1], [\(width) / 2, \(height) / 2], [1, \(height - 2)], [\(width - 2), \(height - 2)]]) {
            const top = document.elementFromPoint(x, y);
            if (top && top !== frame && !frame.contains(top)) return 'other content covers the artwork';
          }
          if ([...frame.querySelectorAll('img[src]')].some((img) => !img.complete)) return 'pictures in the artwork are still loading';
          return '';
        })()
        """
    }
}
