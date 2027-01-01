import Foundation
import ImageFlowConcurrency
import ImageFlowOpenBook

/// What the pages of a preview pass share.
@MainActor
public final class PreviewPass {
    let urls: [String]
    let isRefresh: Bool
    var identity: PreviewCache.Identity?
    /// The sheets that were rendered, or are being rendered, or need not be.
    public internal(set) var completed: Set<Int> = [] { didSet { changes.note() } }
    /// Those shown without the pictures their template draws, whose turn to be rendered with them has not come.
    public internal(set) var incomplete: Set<Int> = [] { didSet { changes.note() } }
    /// The sheets being rendered for the first time.
    public internal(set) var current: Set<Int> = [] { didSet { changes.note() } }
    /// How many pages still render sheets for the first time, and how many are waiting for a sheet's pictures.
    var pagesDrawing = 1 { didSet { changes.note() } }
    public internal(set) var picturing = 0 { didSet { changes.note() } }
    /// Every sheet was rendered once: `incomplete` gets no more.
    var isDrawn: Bool { pagesDrawing == 0 }
    /// How many pages draw at once. On a book of 43 sheets with 14 maps, on a Mac with 12 cores, one of each took 19 s, two of each 13 s, and three of each 12 s.
    static let sheetPages = 2, picturePages = 2
    var failures = 0
    /// The pages wait for each other, and look again when one of these changes.
    private let changes: StateChanges
    private let started = ProcessInfo.processInfo.systemUptime
    var milliseconds: Int { Int((ProcessInfo.processInfo.systemUptime - started) * 1000) }

    init(urls: [String], isRefresh: Bool, changes: StateChanges) { (self.urls, self.isRefresh, self.changes) = (urls, isRefresh, changes) }

    private func visible(_ document: any PreviewCanvas) -> Set<Int> {
        let frames = document.sheetFrames, visible = document.visibleRect
        return Set(frames.indices.filter { frames[$0].intersects(visible) })
    }
    /// Whether a visible sheet has not been rendered once.
    func lacksVisible(_ document: any PreviewCanvas) -> Bool {
        !isDrawn && visible(document).contains { current.contains($0) || !completed.contains($0) }
    }
    /// Whether the pictures of a visible sheet wait for those of this one, which is out of view.
    func isEclipsed(_ index: Int, _ document: any PreviewCanvas) -> Bool {
        let visible = visible(document)
        return !visible.contains(index) && !visible.isDisjoint(with: incomplete)
    }
}
