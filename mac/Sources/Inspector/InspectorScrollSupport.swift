import AppKit

/// Passes the wheel on to the scroll view around it: it shows all of what is in it, and the whole panel scrolls as one.
@MainActor
final class InspectorSectionScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        if let outer = superview?.enclosingScrollView { outer.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }
}
