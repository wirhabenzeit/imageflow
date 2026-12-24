import Foundation
import ImageFlowBook

/// The photo box selected on the page, for the Inspector's section about it.
struct PhotoPlace: Equatable {
    let page: String?
    let box: String
    let attached: [String]
}

/// A state of the book as the window can show it: its sheets, and where their pictures are.
struct ShownBook {
    /// `FollowerBook.number`.
    let number: Int
    /// Whose drawing the previews are of.
    let drawing: String
    let previews: [String]
    let sheets: SidebarState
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
}

/// What the panels of a window show of a book that the app edits itself, but for the asset strip (`StripAssets`). The layout picker and the Inspector are of the book as it is
/// now (`SwiftPanels`), so the window asks for them with every edit. The sheets, with where their pictures are, follow with the document service: `onBook` tells of them.
///
/// An answer is nil when the book has no such sheet.
@MainActor
protocol BookPanels: AnyObject {
    var onBook: ((ShownBook) -> Void)? { get set }
    var onNews: ((PanelNews) -> Void)? { get set }
    /// The book of the last `onBook`, or the one the window was opened with.
    var shown: BookRevision? { get }
    func layouts(of sheet: String) async throws -> PanelAnswer<LayoutsState>?
    /// What a layout is called and whether it is for a `page` or a `spread`: the picker has one tile for a whole family. nil if the template has no such layout.
    func layout(_ id: String) async -> (label: String, span: String)?
    func inspector(of sheet: String, photo: PhotoPlace?) async throws -> PanelAnswer<InspectorForm>?
}
