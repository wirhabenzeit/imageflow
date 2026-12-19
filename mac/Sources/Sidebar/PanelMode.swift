import AppKit

/// How a panel around the canvas shows — the thumbnail sidebar, the inspector and the asset strip — as in the
/// Electron app (src/panels.tsx): at its full, resizable size, as a 72 pt rail of thumbnails only, or not at all.
enum PanelMode: String, CaseIterable {
    case expanded, compact, hidden

    /// The rail's width (or the strip's height) in compact mode, Electron's `compactSize`.
    static let compactExtent: CGFloat = 72

    var title: String {
        switch self {
        case .expanded: "Expanded"
        case .compact: "Compact"
        case .hidden: "Hidden"
        }
    }

    /// Where a divider drag to `extent` lands, Electron's `draggedMode`: at or above the expanded minimum the
    /// panel follows the pointer; below it the panel holds its minimum until the drag is nearer the compact
    /// rail, then the rail, and past half the rail it hides. Each mode holds while the drag is nearer to it
    /// than to the next, so the divider snaps instead of passing through sizes no mode has.
    static func dragged(extent: CGFloat, minimum: CGFloat,
                        compact: CGFloat = compactExtent) -> (mode: PanelMode, extent: CGFloat) {
        if extent >= minimum { return (.expanded, extent) }
        if extent >= (compact + minimum) / 2 { return (.expanded, minimum) }
        return extent >= compact / 2 ? (.compact, compact) : (.hidden, 0)
    }

    /// The mode a panel's measured extent shows: none, the rail, or anything else (its expanded size).
    static func measured(_ extent: CGFloat, compact: CGFloat = compactExtent) -> PanelMode {
        extent < 1 ? .hidden : abs(extent - compact) < 1 ? .compact : .expanded
    }
}
