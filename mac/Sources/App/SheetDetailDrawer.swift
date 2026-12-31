import AppKit
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowUI

/// Keeps the sheets sharp that are zoomed in on and are not the live one, which is sharp by itself: a scroll selects nothing, so any sheet can be the one
/// that is looked at. Their previews are `PreviewCache.width` pixels wide. What is in view of them is drawn as large as it is shown, one sheet after
/// another in hidden pages, and laid over the preview (`SheetDetail`).
///
/// A page takes up to a second to begin and to show a sheet with a map, but some hundredths of one to paint another part of it: the parts follow a scroll.
/// So there are two pages while the canvas is zoomed in: one keeps the sheet in view, the other has the next one ready; with the live sheet alone in view, they have those above and below.
@MainActor
final class SheetDetailDrawer {
    private final class Page {
        let renderer: PreviewRenderer
        /// The address of the sheet it shows or is about to.
        var url: String?
        var preparing: Task<Void, Never>?
        init(_ renderer: PreviewRenderer) { self.renderer = renderer }
    }

    private let workspace: BookWorkspace, document: SheetDocumentView
    private let makeRenderer: () async throws -> PreviewRenderer
    /// Has the live editor, whose sheet is sharp by itself.
    weak var pipeline: PreviewPipeline?
    private var editor: EditorBridge? { pipeline?.editor }
    private var task: Task<Void, Never>?
    /// Numbers the tasks, so that one that was cancelled does not clear the reference of the next.
    private var generation = 0
    /// The preview whose sheet is being drawn.
    private var drawing: UUID?
    private var pages: [Page] = []
    private static let maxPages = 2
    /// When the zoom last changed, and to what. Nothing is drawn while it still changes; a scroll is followed.
    private var zoomed: (at: TimeInterval, width: CGFloat) = (0, 0)
    private static let rest: TimeInterval = 0.08
    /// Where the canvas was, and whether it last went up.
    private var top: CGFloat = 0, goesUp = false
    /// Closes the pages some time after the canvas was zoomed out: a pinch often goes in again.
    private var closing: Task<Void, Never>?
    static var pagesStay: Duration = .seconds(5)
    /// What could not be drawn, by preview and address, is not tried over and over while the canvas is zoomed in.
    private var failed: Set<String> = []
    private var hasEnded = false

    init(workspace: BookWorkspace, document: SheetDocumentView, makeRenderer: @escaping () async throws -> PreviewRenderer) {
        (self.workspace, self.document, self.makeRenderer) = (workspace, document, makeRenderer)
    }

    /// The canvas shows something else, a sheet has another preview, or the live editor went to another sheet.
    func update() {
        guard !hasEnded else { return }
        let shown = shown, needs = needs(shown), wanted = Set(needs.map(\.itemID)), y = document.visibleRect.minY
        if abs(y - top) > 1 { (top, goesUp) = (y, y < top) }
        if let width = shown.first?.pixelWidth, abs(width - zoomed.width) > 1 { zoomed = (ProcessInfo.processInfo.systemUptime, width) }
        document.keepDetails(of: wanted)
        // One of a sheet that is still in view is drawn to its end, and then once more if it was the wrong part.
        if let drawing, !wanted.contains(drawing) { stop() }
        if shown.isEmpty { return closeLater() }
        closing?.cancel()
        closing = nil
        guard task == nil, next(of: needs) != nil || !neighbours(shown).isEmpty else { return }
        generation += 1
        let number = generation
        task = Task { [weak self] in
            await self?.draw()
            if let self, self.generation == number { (self.task, self.drawing) = (nil, nil) }
        }
    }

    /// The window goes.
    func end() {
        hasEnded = true
        closing?.cancel()
        closePages()
    }

    private func stop() {
        task?.cancel()
        generation += 1
        (task, drawing) = (nil, nil)
    }

    private func closeLater() {
        stop()
        guard !pages.isEmpty, closing == nil else { return }
        closing = Task { [weak self] in
            try? await Task.sleep(for: Self.pagesStay)
            guard !Task.isCancelled, let self else { return }
            self.closing = nil
            self.closePages()
        }
    }
    private func closePages() {
        stop()
        let all = pages
        // The next time the canvas is zoomed in, the network may be there again.
        (pages, failed) = ([], [])
        for page in all {
            page.preparing?.cancel()
            Task { await page.renderer.close() }
        }
    }

    /// The sheets in view, if the canvas is zoomed in so far that their previews are too coarse. The small previews of the checks are to be shown as they
    /// are, as long as those of the app would do.
    private var shown: [SheetDetailNeed] { document.detailNeeds.filter { $0.pixelWidth > CGFloat(PreviewCache.fullWidth) } }
    private func needs(_ shown: [SheetDetailNeed]) -> [SheetDetailNeed] { shown.filter { !($0.index == editor?.active && editor?.editorShowsSheet == true) } }

    /// The address of a sheet that can be drawn now: not while another one is opened for editing, nor as long as its preview is to be replaced.
    private func url(of index: Int) -> String? {
        guard let editor, editor.pending == nil, workspace.sheetIDs.count == document.sheets.count, let preview = workspace.sheet(at: index).map(workspace.preview(of:)),
              !preview.url.isEmpty, !preview.isDirty, !document.sheets[index].isExchanged, !failed.contains(key(index)) else { return nil }
        return preview.url
    }
    private func key(_ index: Int) -> String { "\(document.sheets[index].id) \(workspace.previewURL(at: index) ?? "")" }

    /// The first sheet that is not sharp yet, or else one that would not be after scrolling on a little.
    private func next(of needs: [SheetDetailNeed]) -> (need: SheetDetailNeed, url: String)? {
        for isMet in [SheetDetailNeed.isMet, SheetDetailNeed.isMetAhead] {
            for need in needs where !isMet(need)(document.details[need.itemID]) {
                if let url = url(of: need.index) { return (need, url) }
            }
        }
        return nil
    }

    /// The sheets that may come into view next and that no page has yet, as many as there are pages to spare. The likelier one first.
    private func neighbours(_ shown: [SheetDetailNeed]) -> [String] {
        guard let first = shown.first?.index, let last = shown.last?.index else { return [] }
        let likely = (goesUp ? [first - 1, last + 1] : [last + 1, first - 1]).compactMap { url(of: $0) }
        let kept = Set(needs(shown).compactMap { url(of: $0.index) })
        return likely.prefix(max(0, Self.maxPages - kept.count)).filter { url in !pages.contains { $0.url == url } }
    }

    private func draw() async {
        while !Task.isCancelled {
            let left = zoomed.at + Self.rest - ProcessInfo.processInfo.systemUptime
            if left > 0 {
                try? await Task.sleep(for: .seconds(left))
                continue
            }
            let shown = shown
            guard let (need, url) = next(of: needs(shown)) else { return await prepare(neighbours(shown), for: shown) }
            let item = need.itemID, name = key(need.index)
            drawing = item
            do {
                let page = try await page(for: url, besides: shown)
                let begun = ProcessInfo.processInfo.systemUptime
                let drawn = try await page.renderer.detail(url: url, part: need.part, pixelWidth: need.pixelWidth)
                try Task.checkCancellation()
                guard let (image, part) = drawn else {
                    failed.insert(name)
                    continue
                }
                // The sheet may have changed or gone meanwhile.
                guard document.sheets.contains(where: { $0.id == item }) else { continue }
                let isFirst = document.details[item]?.pixelWidth != need.pixelWidth
                document.show(SheetDetail(itemID: item, part: part, pixelWidth: need.pixelWidth, image: image))
                // Not every part of a scroll.
                if isFirst { fputs("Detail: sheet \(need.index + 1), \(image.width) × \(image.height) in \(Int((ProcessInfo.processInfo.systemUptime - begun) * 1000)) ms\n", stderr) }
            } catch {
                if Task.isCancelled { return }
                failed.insert(name)
                fputs("Detail failed for sheet \(need.index + 1): \(error.localizedDescription)\n", stderr)
            }
        }
    }

    /// What is not ready when it comes into view is drawn then, so a failure is no matter here.
    private func prepare(_ urls: [String], for shown: [SheetDetailNeed]) async {
        let width = shown.map { $0.part.width * $0.pixelWidth }.max() ?? 0
        for url in urls {
            guard !Task.isCancelled, let page = try? await page(for: url, besides: shown) else { return }
            page.preparing = Task { try? await page.renderer.prepareDetail(url: url, width: width) }
        }
    }

    /// The page that has the sheet, a new one, or the one whose sheet is farthest from being needed.
    private func page(for url: String, besides shown: [SheetDetailNeed]) async throws -> Page {
        if let page = pages.first(where: { $0.url == url }) { return page }
        if pages.count < Self.maxPages {
            let page = Page(try await makeRenderer())
            guard !Task.isCancelled, !hasEnded else {
                await page.renderer.close()
                throw CancellationError()
            }
            page.url = url
            pages.append(page)
            return page
        }
        let inView = Set(needs(shown).compactMap { self.url(of: $0.index) })
        // The one that was used last is at the end.
        let at = pages.firstIndex { !inView.contains($0.url ?? "") } ?? 0
        let page = pages.remove(at: at)
        page.preparing?.cancel()
        page.url = url
        pages.append(page)
        return page
    }
}
