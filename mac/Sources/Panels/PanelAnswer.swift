import ImageFlowBook
import ImageFlowBookCore

/// The photo box selected on the page, for the Inspector's section about it.
public struct PhotoPlace: Equatable, Sendable {
    public let page: PageSide?
    public let box: String
    public let attached: [String]
    public init(page: PageSide?, box: String, attached: [String]) { (self.page, self.box, self.attached) = (page, box, attached) }
}

/// What a panel shows, and of which book: an edit made there was chosen against that one.
public struct PanelAnswer<State> {
    public let state: State
    public let revision: BookRevision
    public init(state: State, revision: BookRevision) { (self.state, self.revision) = (state, revision) }
}

/// Why a panel may show something else though the book is the same.
public enum PanelNews: Sendable {
    /// The template declares something else.
    case template
    /// The page has drawn a sheet, and said what is marked there.
    case marks
    /// The tiles of the layout picker can be drawn.
    case tiles
    /// Sheets are called something else.
    case names
}
