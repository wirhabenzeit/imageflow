import AppKit

/// The popover's own opaque background, in a colour that stands apart from the window behind it.
/// Shared by the book check and the asset filter popovers.
final class OpaquePopoverBackgroundView: NSView {
    override var isOpaque: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        wantsLayer = true
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = Self.fill.cgColor
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Self.fill.setFill()
        bounds.fill()
    }

    /// Set off from the window behind it: in dark mode the window background matches the inspector, so the popover's
    /// edge disappeared; the control background is darker there and white in light mode.
    private static let fill = NSColor.controlBackgroundColor
}
