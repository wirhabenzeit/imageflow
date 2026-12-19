import AppKit

/// A section's inner scroll view forwards wheel events to the inspector's outer scroll view: the sections are
/// always laid out at their full content height, so the whole pane scrolls as one view.
@MainActor
final class InspectorSectionScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        var ancestor = superview
        while let view = ancestor, !(view is InspectorSectionScrollView) {
            if let outer = view as? NSScrollView, !(outer is InspectorSectionScrollView) {
                outer.scrollWheel(with: event)
                return
            }
            if view is InspectorSectionScrollView { break }
            ancestor = view.superview
        }
        super.scrollWheel(with: event)
    }
}

extension NSView {
    /// Marks the inspector's pane (or the standalone window's content view in unit tests) for layout after a
    /// section changes its height, even though the section now sits inside the pane's scrolling document view.
    func invalidateInspectorLayout() {
        var view: NSView? = self
        while let current = view {
            current.needsLayout = true
            view = current.superview
        }
    }
}
