import Foundation

/// How the canvas lays out the sheets: below each other, or in a grid.
public struct CanvasLayout: Equatable, Codable, Sendable {
    public var isGrid: Bool
    /// Of the grid, also while the sheets are below each other.
    public private(set) var columns: Int

    public init(isGrid: Bool = false, columns: Int = 2) { (self.isGrid, self.columns) = (isGrid, min(max(columns, 1), 4)) }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(isGrid: try values.decode(Bool.self, forKey: .isGrid), columns: try values.decode(Int.self, forKey: .columns))
    }
}

/// The modes of the three panels around the canvas.
public struct PanelModes: Equatable, Codable, Sendable {
    public var sidebar: PanelMode, assets: PanelMode, inspector: PanelMode
    public init(sidebar: PanelMode = .expanded, assets: PanelMode = .expanded, inspector: PanelMode = .expanded) {
        (self.sidebar, self.assets, self.inspector) = (sidebar, assets, inspector)
    }
}

/// How one window is arranged around its book. Each window has its own (`BookWorkspace`). macOS keeps it with the window, to open it again so, and the app keeps the one that was
/// changed last, for the next new window (`PanelPreferences.layout`). What is of the book (a hidden cover) and what passes (Focus Mode, the zoom, the guides) is not in it.
public struct BookWindowLayout: Equatable, Codable, Sendable {
    public var modes: PanelModes
    /// Of the expanded panes; nil for one that the user has not dragged.
    public var sidebarWidth: Double?, inspectorWidth: Double?
    /// Likewise. What was kept before the window had it lacks it.
    public var assetsHeight: Double?
    public var canvas: CanvasLayout

    public init(modes: PanelModes = .init(), sidebarWidth: Double? = nil, inspectorWidth: Double? = nil, assetsHeight: Double? = nil, canvas: CanvasLayout = .init()) {
        (self.modes, self.sidebarWidth, self.inspectorWidth, self.assetsHeight, self.canvas) = (modes, sidebarWidth, inspectorWidth, assetsHeight, canvas)
    }
}
