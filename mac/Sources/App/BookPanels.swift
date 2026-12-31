import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowUI

/// The photo box selected on the page, for the Inspector's section about it.
struct PhotoPlace: Equatable {
    let page: PageSide?
    let box: String
    let attached: [String]
}

/// What a panel shows, and of which book: an edit made there was chosen against that one.
struct PanelAnswer<State> {
    let state: State
    let revision: BookRevision
}

/// Why a panel may show something else though the book is the same.
enum PanelNews {
    /// The template declares something else.
    case template
    /// The page has drawn a sheet, and said what is marked there.
    case marks
    /// The tiles of the layout picker can be drawn.
    case tiles
    /// Sheets are called something else.
    case names
}

/// What the panels of a window show of a book that the app edits itself, but for the asset strip (`StripAssets`). The sheets, the layout picker and the Inspector are of the book
/// as it is now (`SwiftPanels`), so the window asks for them with every edit. Where the pictures of the sheets are follows once the book is drawn (`LocalDrawings`): `onDrawing` tells of it.
///
/// An answer is nil when the book has no such sheet.
@MainActor
protocol BookPanels: AnyObject {
    var onDrawing: ((ShownDrawing) -> Void)? { get set }
    var onNews: ((PanelNews) -> Void)? { get set }
    /// The newest there is.
    var drawing: ShownDrawing? { get }
    /// Throws while nothing is known of what the template declares.
    func sheets() async throws -> ShownSheets
    /// `page`: which one is meant, of a sheet whose pages have a layout each; nil: the left one.
    func layouts(of sheet: String, page: PageSide?) async throws -> PanelAnswer<LayoutsState>?
    /// What a layout is called and whether it is for a `page` or a `spread`: the picker has one tile for a whole family. nil if the template has no such layout.
    func layout(_ id: String) async -> (label: String, span: Span)?
    func inspector(of sheet: String, page: PageSide?, photo: PhotoPlace?) async throws -> PanelAnswer<InspectorForm>?
    /// The settings of the whole book, for which it needs no sheet.
    func bookSettings() async throws -> PanelAnswer<InspectorForm>
}
