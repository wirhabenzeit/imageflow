import AppKit
import ImageFlowUI

/// The bar in the app's icon in the Dock while something is exported, imported or downloaded. SwiftUI has nothing for the Dock.
@MainActor
enum DockProgress {
    private static var all = CombinedProgress()
    /// What the bar shows now; nil without one.
    static var share: Double? { all.share }
    /// For checks: the shares that were shown.
    private(set) static var shown: [Double] = []

    /// `task`: a name for it, the same until it has finished. `progress` nil: it has.
    static func show(_ task: String, _ progress: (done: Int?, total: Int?)?) {
        let before = all.share
        if let progress { all.update(task, done: progress.done, total: progress.total) } else { all.finish(task) }
        guard all.share != before else { return }
        let tile = NSApp.dockTile
        if let share = all.share {
            shown.append(share)
            let view = tile.contentView as? DockBar ?? DockBar(frame: NSRect(origin: .zero, size: tile.size))
            view.share = share
            tile.contentView = view
        } else { tile.contentView = nil }
        tile.display()
    }
}

private final class DockBar: NSView {
    var share = 0.0
    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)
        let bar = NSRect(x: bounds.width * 0.1, y: bounds.height * 0.08, width: bounds.width * 0.8, height: bounds.height * 0.09), inner = bar.insetBy(dx: 1.5, dy: 1.5)
        NSColor.black.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: bar, xRadius: bar.height / 2, yRadius: bar.height / 2).fill()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(origin: inner.origin, size: NSSize(width: max(inner.height, inner.width * share), height: inner.height)), xRadius: inner.height / 2, yRadius: inner.height / 2).fill()
    }
}
