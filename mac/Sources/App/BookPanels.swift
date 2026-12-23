import Foundation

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
    /// The same book, drawn again: a picture has arrived, say.
    var isRedrawn = false
}

/// What the panels of a window show of a book that the app edits itself. Today the document service answers (`ServiceFollower`); each of these can move to
/// Swift by itself, and nothing else knows who answers.
///
/// An answer is nil when it is of an older book than the window shows. A newer book is told by `onBook`, after which the window asks again.
@MainActor
protocol BookPanels: AnyObject {
    var onBook: ((ShownBook) -> Void)? { get set }
    func layouts(of sheet: String) async throws -> LayoutsState?
    func inspector(of sheet: String, photo: PhotoPlace?) async throws -> InspectorState?
    func assets() async throws -> AssetState?
}
