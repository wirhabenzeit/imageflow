import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowEditing
import ImageFlowLocations
import ImageFlowPictures

/// A text of the book as the text editor reads and writes it (`openSource` of desktop/markdown-windows.ts). It is looked up by its ID each time: it may be renamed, located or copied into the book
/// while its window is open.
@MainActor
public final class BookText {
    public struct Place: Equatable, Sendable { public let name: String, linkedPath: String?, dialect: String? }
    public let id: String
    /// Its window can outlive the book for a moment.
    private weak var owner: BookEditing?
    private var known: (revision: BookRevision, locations: SourceLocations, source: FileSource, place: Place)?
    /// What is typed without a long pause is one step of Undo in the book.
    private var run = (id: UUID().uuidString, last: ContinuousClock.now)
    private static let pause = Duration.seconds(60)

    public init(_ id: String, in editing: BookEditing) { (self.id, owner) = (id, editing) }

    private struct Closed: LocalizedError { var errorDescription: String? { "The book is closed." } }
    private func editing() throws -> BookEditing {
        guard let owner else { throw Closed() }
        return owner
    }
    private struct Gone: LocalizedError { var errorDescription: String? { "This text was removed from the book. Copy what you typed here if you still need it." } }

    public func place() async throws -> Place { try await source().place }
    private func source() async throws -> (source: FileSource, place: Place, book: BookSnapshot) {
        let editing = try self.editing(), book = await editing.session.current.snapshot, locations = await editing.session.sourceLocations
        if let known, known.revision == book.revision, known.locations == locations { return (known.source, known.place, book) }
        guard let source = FileSource.document(id, in: book.project, locations), source.kind == .markdown, let text = try await editing.queue.sources().sources.texts.first(where: { $0.id == id }) else { throw Gone() }
        let place = Place(name: text.fileName, linkedPath: source.isLinked && !source.path.isEmpty ? source.path : nil, dialect: text.dialect)
        known = (book.revision, locations, source, place)
        return (source, place, book)
    }
    /// Of a linked text, the original: throws why it is not there.
    private func original(_ source: FileSource, _ book: BookSnapshot) async throws -> String {
        let locations = try await editing().session.sourceLocations
        return try await offMain { try source.original(in: book.folder, locations).path }
    }

    public func read() async throws -> String {
        let (source, _, book) = try await source()
        guard source.isLinked else {
            guard let contents = book.documents[source.path] else { throw BookEditing.SourceFailure(errorDescription: "The text’s file is missing from the book.") }
            return try LinkedText.text(contents)
        }
        let path = try await original(source, book)
        return try await offMain { try LinkedText.read(path) }
    }
    /// Only over `expected`: a text that has changed meanwhile is not written.
    public func write(_ text: String, over expected: String) async throws {
        let editing = try self.editing(), (source, _, book) = try await source()
        if source.isLinked { return try await editing.session.write(text, toLinked: original(source, book), expecting: expected) }
        guard text.utf8.count <= LinkedText.maximum else { throw LinkedText.Problem.tooLarge }
        guard book.documents[source.path] == Data(expected.utf8) else { throw LinkedText.Problem.changed }
        if ContinuousClock.now - run.last > Self.pause { run.id = UUID().uuidString }
        run.last = .now
        let request = EditRequest(basedOn: book.revision, edit: .text(ExactString(id), contents: ExactString(text)), label: "Edit text", ifStale: .applyBeside)
        if case .refused(let refusal) = await editing.queue.request(request, terms: EditTerms(run: run.id)) {
            throw refusal.code == EditRefusal.stale ? LinkedText.Problem.changed : BookEditing.SourceFailure(errorDescription: BookEditing.words(refusal))
        }
    }
    /// Whether it is a text of an original outside the book that cannot be had here: the book then shows its own copy of it.
    public func isAway() async throws -> Bool {
        let (source, _, book) = try await source()
        guard source.isLinked else { return false }
        return (try? await original(source, book)) == nil
    }
}
