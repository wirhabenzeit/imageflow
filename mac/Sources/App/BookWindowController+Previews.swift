import AppKit
import ImageFlowLiveEditor
import ImageFlowMacViews
import ImageFlowUI

/// What `PreviewPipeline` has its window do.
extension BookWindowController: PreviewCanvas {
    var sheets: [SheetItem] { canvas.document.sheets }
    var sheetFrames: [CGRect] { canvas.document.sheetFrames }
    var visibleRect: CGRect { canvas.document.visibleRect }
    func show(_ items: [SheetItem]) { showItems(items) }

    /// Neither the sidebar nor the canvas shows a placeholder for a frame then. A row of the sidebar that is out of view decodes its preview as it is scrolled there.
    func prepare(_ item: SheetItem, at index: Int) async {
        if sidebar.sheets.isNear(index) { await SidebarThumbnailStore.shared.prepare(item) }
        guard sheetFrames.indices.contains(index), sheetFrames[index].intersects(visibleRect) else { return }
        await SheetImageCache.shared.prepareReplacement(item, pixelWidth: sheetFrames[index].width * bookWindow.backingScaleFactor * canvas.magnification)
    }
    /// A sheet that had none yet stands there like the others of the book: the cover has other proportions, and so has every sheet after a change of the format. The canvas is laid out anew then, and
    /// what is in the middle of the view stays there.
    func put(_ item: SheetItem, at index: Int) {
        let frame = sheetFrames.indices.contains(index) ? sheetFrames[index] : .zero
        canvas.document.sheets[index] = item
        // Not for the fraction of a pixel by which two pictures of a sheet can differ.
        if frame.height > 0, abs(frame.width / frame.height / item.aspectRatio - 1) > 0.002 { canvas.updateDocumentLayout(preservingViewport: true) }
    }
    func drawNow() { canvas.document.displayIfNeeded() }
    func previewsChanged() { sidebar.sync() }
    func previewShown() { details.update() }
    func show(tiles: [String: CGImage], for key: String) { inspector.layoutPicker.applyImages(tiles, for: key) }
    func report(problem: String) { report(problem) }

    /// The editor, the selection or the view is another one: what waits for that looks again.
    func previewsMayGoOn() {
        previews.windowChanged()
        details?.update()
    }
}
