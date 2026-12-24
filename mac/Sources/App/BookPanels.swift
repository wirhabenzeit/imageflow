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

/// What the panels of a window show of a book that the app edits itself, but for the asset strip, which is Swift's (`StripAssets`). Today the document service answers (`ServiceFollower`); each of these can move to
/// Swift by itself, and nothing else knows who answers.
///
/// An answer is nil when it is of an older book than the window shows. A newer book is told by `onBook`, after which the window asks again.
@MainActor
protocol BookPanels: AnyObject {
    var onBook: ((ShownBook) -> Void)? { get set }
    /// The book of the last `onBook`, or the one the window was opened with.
    var shown: BookRevision? { get }
    func layouts(of sheet: String) async throws -> PanelAnswer<LayoutsState>?
    func inspector(of sheet: String, photo: PhotoPlace?) async throws -> PanelAnswer<InspectorState>?
}
