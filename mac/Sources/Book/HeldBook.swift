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
    private let named = Mutex<Choice?>(nil)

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
    /// The template and the format that the book names.
    public struct Choice: Equatable, Sendable {
        public let templateID: String, format: String?
    }
    /// What it names, before there are declarations to read the book by; nil if `project.json` is no book. That file is read once for this, and not at all where the book was read.
    public var choice: Choice? {
        if let known = named.withLock({ $0 }) { return known }
        struct Project: Decodable { struct Named: Decodable { let id: String }; let template: Named, format: String? }
        let choice: Choice
        if let book = read.withLock({ $0?.book }), let id = book.templateID { choice = Choice(templateID: id.text, format: book.chosenFormat?.text) }
        else if let project = try? JSONDecoder().decode(Project.self, from: project) { choice = Choice(templateID: project.template.id, format: project.format) }
        else { return nil }
        named.withLock { $0 = choice }
        return choice
    }
    /// Whether it is of a book with these manifests. Texts do not matter: the core knows them by their names alone.
    public func isOf(project: Data, photos: Data) -> Bool { self.project == project && self.photos == photos }
}
