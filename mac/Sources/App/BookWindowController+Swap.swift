import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowOpenBook
import UniformTypeIdentifiers
import ImageFlowUI

/// The live sheet with its pages swapped, over the editor until that has drawn the change. Clicks go through to the editor.
final class SwappedSheetView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A swap of a sheet's pages shows at once: the pictures there are of the sheet, cut at the gutter and put together the other way round, in
/// the sidebar and on the canvas. What is drawn of the changed book replaces them. Only a sheet that is laid out as two pages can be swapped, and
/// neither page's layout changes with its side but for the margins and page numbers, so the stand-in is what comes, or nearly.
extension BookWindowController {
    struct SwappedSheet {
        let before: SheetItem, standIn: SheetItem
    }

    func showSwapped(_ sheet: String) -> SwappedSheet? {
        guard let index = workspace.sheets?.ids.firstIndex(of: sheet), canvas.document.sheets.indices.contains(index) else { return nil }
        coverLiveSheet(index)
        let before = canvas.document.sheets[index]
        guard let standIn = SheetItem(swappingPagesOf: before) else { return nil }
        SheetImageCache.shared.exchange(before, for: standIn)
        SidebarThumbnailStore.shared.exchange(before, for: standIn)
        canvas.document.sheets[index] = standIn
        sidebar.sync()
        return SwappedSheet(before: before, standIn: standIn)
    }

    /// `book`: the one with the swap; nil if there is none, and the sheet is again as it was.
    func pagesSwapped(_ swapped: SwappedSheet?, _ book: BookRevision?) {
        guard let book else {
            editorBridge.swappedLiveSheet = nil
            // Unless it has been drawn meanwhile.
            guard let swapped, let index = canvas.document.sheets.firstIndex(where: { $0.id == swapped.standIn.id }) else { return }
            canvas.document.sheets[index] = swapped.before
            return sidebar.sync()
        }
        guard let cover = editorBridge.swappedLiveSheet, let browser = editorBridge.browser else { return }
        Task { [weak self] in
            _ = try? await self?.engine.evaluate(browser, Self.untilDrawn(book.id))
            // The picture of the frame is on its way to the screen.
            try? await Task.sleep(for: .milliseconds(50))
            guard let self, self.editorBridge.swappedLiveSheet === cover else { return }
            self.editorBridge.swappedLiveSheet = nil
        }
    }

    private func coverLiveSheet(_ index: Int) {
        guard index == editorBridge.activeIndex, let browser = editorBridge.browser, browser.alphaValue >= 0.5, let container = editorBridge.editorContainer else { return editorBridge.swappedLiveSheet = nil }
        // A second swap before the first is drawn is of what is on show.
        let shown = editorBridge.swappedLiveSheet.flatMap { $0.image?.cgImage(forProposedRect: nil, context: nil, hints: nil) } ?? Self.picture(of: browser)
            ?? SheetImageCache.shared.nearestImage(for: canvas.document.sheets[index].id, bucket: SheetImageCache.buckets.last!)
        guard let shown, let image = exchangingHalves(of: shown) else { return editorBridge.swappedLiveSheet = nil }
        let cover = SwappedSheetView(frame: container.bounds)
        cover.imageScaling = .scaleAxesIndependently
        cover.image = NSImage(cgImage: image, size: container.bounds.size)
        cover.autoresizingMask = [.width, .height]
        container.addSubview(cover, positioned: .above, relativeTo: browser)
        editorBridge.swappedLiveSheet = cover
    }

    /// What the editor's view shows now; nil if AppKit cannot draw it into a bitmap.
    private static func picture(of browser: NSView) -> CGImage? {
        guard let bitmap = browser.bitmapImageRepForCachingDisplay(in: browser.bounds) else { return nil }
        browser.cacheDisplay(in: browser.bounds, to: bitmap)
        return bitmap.cgImage
    }

    /// Answers when the live sheet shows this book, or a later one, and at the latest after some seconds.
    private static func untilDrawn(_ revision: String) -> String {
        """
        (async () => {
          const wanted = \(PreviewImage.jsonLiteral(revision)), started = Date.now(), first = document.querySelector('iframe.canvas-live-frame[data-current]')?.dataset.revision;
          const next = () => new Promise((resolve) => { const timer = setTimeout(resolve, 100); requestAnimationFrame(() => { clearTimeout(timer); resolve(); }); });
          for (let passed = 0; passed < 5000; passed = Date.now() - started) {
            const shown = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]')?.dataset.revision;
            if (shown && (shown === wanted || passed > 1000 && shown !== first)) break;
            await next();
          }
          await next();
          await next();
          return 'drawn';
        })()
        """
    }
}
