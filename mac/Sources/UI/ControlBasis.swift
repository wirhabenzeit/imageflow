import Foundation

/// What a control was showing when the user began to change it: which book, and what its value belonged to there. The change is meant for that.
public struct ControlBasis: Equatable, Sendable {
    /// The app's own revision of the book; nil where the document service edits it.
    public let revision: String?
    public let spread: String
    public let page: String?
    public let layout: String?
    /// The photo box whose setting it is, and the photo in it.
    public var box: String?
    public var photo: String?

    public init(revision: String?, spread: String, page: String?, layout: String?, box: String? = nil, photo: String? = nil) {
        self.revision = revision
        self.spread = spread
        self.page = page
        self.layout = layout
        self.box = box
        self.photo = photo
    }
}
