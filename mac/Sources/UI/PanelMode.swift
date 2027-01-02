import CoreGraphics
import Foundation

/// How a panel around the canvas shows — the thumbnail sidebar, the inspector and the asset strip — as in the
/// Electron app: at its full, resizable size, as a narrow rail of thumbnails only, or not at all.
public enum PanelMode: String, CaseIterable, Codable, Sendable {
    case expanded, compact, hidden

    /// The width of a side pane as a rail.
    public static let compactExtent: CGFloat = 88

    public var title: String {
        switch self {
        case .expanded: "Expanded"
        case .compact: "Compact"
        case .hidden: "Hidden"
        }
    }

    /// Where a drag of the asset panel's edge to `extent` lands, Electron's `draggedMode`: at or above the expanded minimum the
    /// panel follows the pointer; below it the panel holds its minimum until the drag is nearer the compact
    /// rail, then the rail, and past half the rail it hides. Each mode holds while the drag is nearer to it
    /// than to the next, so the divider snaps instead of passing through sizes no mode has.
    public static func dragged(extent: CGFloat, minimum: CGFloat, compact: CGFloat) -> (mode: PanelMode, extent: CGFloat) {
        if extent >= minimum { return (.expanded, extent) }
        if extent >= (compact + minimum) / 2 { return (.expanded, minimum) }
        return extent >= compact / 2 ? (.compact, compact) : (.hidden, 0)
    }

    /// Where the edge is one step further up or down, for who moves it without a pointer: nothing, the rail, the least height, and from there by `step`.
    public static func stepped(from extent: CGFloat, up: Bool, by step: CGFloat, minimum: CGFloat, compact: CGFloat) -> CGFloat {
        // The layout may round a place by a little.
        let slack: CGFloat = 1
        if up { return extent < compact - slack ? compact : extent < minimum - slack ? minimum : extent + step }
        return extent > minimum + slack ? max(minimum, extent - step) : extent > compact + slack ? compact : 0
    }
}
