import Foundation
import ImageFlowBookCore
import Synchronization

/// What the template of a book declares. The manifests are read by it, and are read again by the next one after an edit of the template.
public struct BookDeclarations: Sendable {
    public let template: Template
    fileprivate let id = UUID()
    public init(_ template: Template) { self.template = template }
}

/// A state of the book as the document core holds it, with the two manifests it is.
///
/// Each `BookSnapshot` has one, and all snapshots with the same manifests share it: also the one that Undo returns to, whose step kept it. The state that an edit left is there
/// from the start. One that came from the disk, such as the book as it was opened, is read when it is first asked for, since that takes the declarations.
public final class HeldBook: Sendable {
    public let project: Data, photos: Data
    private let read: Mutex<(book: LiveBook, declarations: UUID)?>

    /// Manifests that nobody has read yet.
    public init(project: Data, photos: Data) {
        (self.project, self.photos) = (project, photos)
        read = Mutex(nil)
    }
    /// `book` is what the manifests say, read by the declarations.
    public init(project: Data, photos: Data, _ book: LiveBook, by declarations: BookDeclarations) {
        (self.project, self.photos) = (project, photos)
        read = Mutex((book, declarations.id))
    }

    /// Throws if the manifests are no book.
    public func book(by declarations: BookDeclarations) throws -> LiveBook {
        if let known = read.withLock({ $0 }), known.declarations == declarations.id { return known.book }
        let book = try LiveBook(project: Array(project), photos: Array(photos), template: declarations.template)
        read.withLock { $0 = (book, declarations.id) }
        return book
    }
    /// Whether it is of a book with these manifests. Texts do not matter: the core knows them by their names alone.
    public func isOf(project: Data, photos: Data) -> Bool { self.project == project && self.photos == photos }
}
