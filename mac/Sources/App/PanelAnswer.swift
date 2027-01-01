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
