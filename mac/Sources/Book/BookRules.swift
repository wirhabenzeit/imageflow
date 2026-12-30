import Foundation

/// The seam between the store and the document rules: "given this book and this command, what is the new book?".
/// Where the rules run (JavaScriptCore, the app's Chromium, Swift) does not matter to the store. It passes documents and
/// takes them back as bytes, and calls one function at a time per book, never from the main thread's actor.
///
/// Each call has a time limit (`rulesPatience` of `BookSession.open`). A call that has not answered by then is cancelled and
/// given up; the store ignores what it still returns, and may call again while it runs.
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

    /// Carries out `commands`, whose form only the caller and the rules know.
    func apply(_ commands: Data, to book: BookSnapshot, context: RulesContext) async throws -> BookChange

    /// The same for commands that are Swift values already. Rules that know their type need not read them from JSON; the others get their `data`.
    func apply(_ commands: any RulesInput, to book: BookSnapshot, context: RulesContext) async throws -> BookChange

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
    public func apply(_ commands: any RulesInput, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
        try await apply(commands.data, to: book, context: context)
    }
}

/// A book of formats 1 to 7 in the newest format, and what it said of this Mac, which that has no place for.
public struct BookConversion: Equatable, Sendable {
    public let project: Data, photos: Data
    /// The path of each linked source, by its key, and what Photos here calls a photo, by its ID.
    public let paths: [String: String], locals: [String: String]
    public init(project: Data, photos: Data, paths: [String: String] = [:], locals: [String: String] = [:]) { (self.project, self.photos, self.paths, self.locals) = (project, photos, paths, locals) }
}

/// What the rules are given, as a Swift value of theirs. The store passes it on and does not look into it.
public protocol RulesInput: Equatable, Sendable {
    /// The same as JSON, for rules that do not know the type.
    var data: Data { get }
}
extension RulesInput {
    fileprivate func isEqual(to other: any RulesInput) -> Bool { other as? Self == self }
}

/// What the rules need besides the book's files, passed on as given: the template's declarations and the photos' sizes,
/// say. As JSON from outside, and as a value from the app's own code.
public struct RulesContext: Equatable, Sendable {
    /// nil for facts that came as JSON.
    public let input: (any RulesInput)?
    private let given: Data
    /// As JSON, whichever way they came.
    public var facts: Data { input?.data ?? given }

    public init(facts: Data = Data()) { (input, given) = (nil, facts) }
    public init(_ input: any RulesInput) { (self.input, given) = (input, Data()) }

    public static func == (a: RulesContext, b: RulesContext) -> Bool {
        if let mine = a.input, let other = b.input { return mine.isEqual(to: other) }
        return a.facts == b.facts
    }
}

public enum FileEdit: Equatable, Sendable {
    case write(Data)
    case remove
}

/// What a command does to the book: whole new contents of the documents it touches. The others stay as they are, byte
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
    public var reply: Data?
    /// The book after the change as the rules hold it, so that they need not read the bytes again. The session looks not into
    /// it. It comes back as `BookSnapshot.rulesState` whenever the documents are byte for byte those of this change, also after
    /// Undo and Redo, and is kept as long as the step (`BookHistory.maximumSteps`). It is dropped when the session had to put
    /// the `bookId` into `project.json` itself; rules that write `BookSnapshot.bookID` avoid that.
    public var rulesState: (any Sendable)?

    public init(edits: [String: FileEdit], label: String, undoable: Bool = true, reply: Data? = nil, rulesState: (any Sendable)? = nil) {
        self.edits = edits
        self.label = label
        self.undoable = undoable
        self.reply = reply
        self.rulesState = rulesState
    }
}
