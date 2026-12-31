import Foundation

/// The document rules as the store asks them: "given this book and this edit, what is the new book?". `SwiftBookRules` puts the document core there; tests of the store put rules of their own there.
///
/// The store calls one function at a time per book, never from the main thread's actor. A call is given up when its caller is cancelled or the book closes: it is cancelled, the store ignores what it
/// still returns, and may call again while it runs. It has no time limit: the rules compute, and what they wait for, the declarations of a template, has a limit of its own.
///
/// An implementation returns whole files as Electron would write them (two-space JSON and a final newline), sets the
/// `schemaVersion` that the project and the photo index need together (`withBookFormat`), and must not call the session.
/// The `bookId` is the store's: it puts its own back into a `project.json` that lacks it or has another.
public protocol BookRules: Sendable {
    /// Whether the app can show this book: the whole of `projectSchema` and `photoIndexSchema`. The store asks when it
    /// opens a book and before it takes in manifests changed outside. Throws what to tell the user. When a book is opened, this is
    /// the snapshot, with the revision, that the session begins with; for a change from outside the revision is one nobody sees.
    func validate(_ book: BookSnapshot) async throws

    /// The manifests of a book of formats 1 to 7 in the newest format; nil for a book that is in it, and for rules that write what they are given. Throws if the book cannot be converted as it is.
    ///
    /// No default: rules that write a newer format than they are given have to say so, or the store would save it without having asked the user.
    func conversion(of book: BookSnapshot) async throws -> BookConversion?

    /// Carries out an edit.
    func apply(_ edit: BookEdit, to book: BookSnapshot, context: RulesContext) async throws -> BookChange

    /// Takes back (`.undo`) or repeats (`.redo`) a step on a book that has moved on since. The store does both itself, byte
    /// for byte, except in two cases, in which `ProjectSession.undo` in desktop/ says what must survive:
    /// - a change that is not undoable touched the step's files since (a linked photo located again, say);
    /// - Undo would take a photo or file out of the book's list, as after an import of files. It stays listed: its copy stays in
    ///   the book folder, and nothing else would ever show or remove it. Not so after a step with `takesSourcesBack`.
    ///
    /// Revert to Last Opened asks for it too, with a step that leads from the book as it was opened to the present one.
    func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange

    /// How to read the version that ImageFlow 1.0 has staged for a pull it did not finish. nil: such a book is refused (`BookError.unfinishedSync`).
    nonisolated var stagedStates: (any StagedStateReader)? { get }
}

extension BookRules {
    public nonisolated var stagedStates: (any StagedStateReader)? { nil }
}

/// A book of formats 1 to 7 in the newest format, and what it said of this Mac, which that has no place for.
public struct BookConversion: Equatable, Sendable {
    public let project: Data, photos: Data
    /// The path of each linked source, by its key, and what Photos here calls a photo, by its ID.
    public let paths: [String: String], locals: [String: String]
    public init(project: Data, photos: Data, paths: [String: String] = [:], locals: [String: String] = [:]) { (self.project, self.photos, self.paths, self.locals) = (project, photos, paths, locals) }
}

public enum FileEdit: Equatable, Sendable {
    case write(Data)
    case remove
}
extension [String: FileEdit] {
    /// The documents after these edits.
    func applied(to documents: [String: Data]) -> [String: Data] {
        reduce(into: documents) { result, edit in
            if case .write(let bytes) = edit.value { result[edit.key] = bytes } else { result[edit.key] = nil }
        }
    }
}

/// What an edit does to the book: whole new contents of the documents it touches. The others stay as they are, byte
/// for byte. It may write the manifests and texts (`texts/…`), and remove texts.
public struct BookChange: Sendable {
    public var edits: [String: FileEdit]
    /// What Undo names it.
    public var label: String
    /// False for a change of where a source is, which Undo never takes back.
    public var undoable: Bool
    /// Undo takes the photos and files that this adds off the book's lists again. For those that have no copy in the book's folder.
    public var takesSourcesBack = false
    /// What the rules answer the caller besides the book, passed through.
    public var report: EditReport
    /// The book after the change, so that nobody needs to read it from the bytes. It becomes that of the snapshot, unless the session had to put the `bookId` into `project.json` itself; rules that write
    /// `BookSnapshot.bookID` avoid that.
    public var held: HeldBook?

    public init(edits: [String: FileEdit], label: String, undoable: Bool = true, report: EditReport = EditReport(), held: HeldBook? = nil) {
        (self.edits, self.label, self.undoable, self.report, self.held) = (edits, label, undoable, report, held)
    }
}
