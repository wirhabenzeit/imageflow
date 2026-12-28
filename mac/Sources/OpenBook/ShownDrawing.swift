import Foundation

/// Where the pictures of a book's sheets are. It comes later than the sheets, so each is found by the id of its spread: the sheets on show may be others by then.
public struct ShownDrawing {
    /// `FollowerBook.number` of the book that is drawn.
    public let number: Int
    /// The drawing's own name: one book can be drawn again, with other pictures.
    public let id: String
    public let previews: [String: String]
    /// It follows changes of the book, whose sheets the window knows.
    public var followsEdit: Bool
    /// The sheets that look different besides those of the changes; nil: all.
    public var redraw: Set<String>?
}
