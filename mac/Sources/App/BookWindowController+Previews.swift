import Foundation
import ImageFlowOpenBook
import ImageFlowUI

/// What the window, its panels and the sync ask of the pictures that `PreviewPipeline` draws.
extension BookWindowController {
    var previewTask: Task<Void, Never>? { previews.previewTask }
    var previewPass: PreviewPass? { previews.previewPass }
    var previewURLs: [String] {
        get { previews.previewURLs }
        set { previews.previewURLs = newValue }
    }
    var changedBeforeShown: Bool {
        get { previews.changedBeforeShown }
        set { previews.changedBeforeShown = newValue }
    }
    var renderingLayoutKey: String? { previews.renderingLayoutKey }
    var tileClock: TileClock? {
        get { previews.tileClock }
        set { previews.tileClock = newValue }
    }

    func previewFile(_ index: Int) -> URL { previews.previewFile(index) }
    func beginPreviewPass(_ urls: [String], first: Int, refreshing: Set<Int>? = nil) { previews.beginPreviewPass(urls, first: first, refreshing: refreshing) }
    func renderLayoutPreviews(_ state: LayoutsState, sheet: Int) { previews.renderLayoutPreviews(state, sheet: sheet) }
    func closeLayoutPreviewRenderer() { previews.closeLayoutPreviewRenderer() }
}
