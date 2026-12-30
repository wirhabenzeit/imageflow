import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules

public enum EditOutcome: Sendable {
    case applied(AppliedEdit)
    /// The book was that way already, which `messages` may say, or there was nothing to undo. The revision is the one before.
    case unchanged(BookRevision, BookHistoryState, messages: [String])
    /// Nothing was changed.
    case refused(EditRefusal)
}

/// A committed edit, with what the app has to pass on. It need not be saved yet.
public struct AppliedEdit: Sendable {
    public let follower: FollowerBook
    /// What Undo and Redo offered right after it.
    public var history: BookHistoryState { follower.history }
    public var revision: BookRevision { follower.revision }
    let reply: Data?
    /// What the history of saves calls it (`BookCheckpoint`); nil when neither manifest changed.
    public let checkpoint: String?
    /// The book it left.
    public var book: BookSnapshot { follower.snapshot }
    /// What each command says that it did; none for Undo and Redo.
    public var messages: [String] { Self.messages(reply, "messages") }
    static func messages(_ reply: Data?, _ key: String) -> [String] { reply.flatMap { try? JSONParser.parse($0) }?.object?.array(key)?.items.compactMap(\.string) ?? [] }
}

/// What the rules say of a batch, carried out or only planned: the reply of `SwiftBookRules.apply` without the change itself.
public struct EditReport: Equatable, Sendable {
    public private(set) var messages: [String] = [], unchanged: [String] = []
    /// In the order of the book.
    public private(set) var affectedSpreads: [String] = []
    public private(set) var affectsCover = false, reflow = false
    /// How many spreads only moved to other pages, in words.
    public private(set) var renumbered: String?
    /// The spreads that got a name in the batch, by that name.
    public private(set) var references: [(name: String, spread: String)] = []

    /// Of what `EditTerms.origin` is given. Empty for nil.
    public init(_ reply: Data?) {
        guard let reply, let fields = (try? JSONParser.parse(reply))?.object else { return }
        func texts(_ key: String) -> [String] { fields.array(key)?.items.compactMap(\.string) ?? [] }
        (messages, unchanged, affectedSpreads) = (texts("messages"), texts("unchanged"), texts("affectedSpreads"))
        (affectsCover, reflow, renumbered) = (fields["affectedCover"]?.bool == true, fields["reflow"]?.bool == true, fields.string("renumbered"))
        references = (fields.object("references")?.entries ?? []).compactMap { entry in entry.value.string.map { (entry.key, $0) } }
    }
    public static func == (a: EditReport, b: EditReport) -> Bool {
        a.messages == b.messages && a.unchanged == b.unchanged && a.affectedSpreads == b.affectedSpreads && a.affectsCover == b.affectsCover && a.reflow == b.reflow
            && a.renumbered == b.renumbered && a.references.elementsEqual(b.references) { $0 == $1 }
    }
}

/// The book as its pages have to show it: what the session will save, before it does.
public struct FollowerBook: Equatable, Sendable {
    /// Orders the states of one open book: of two, the one with the higher number is the later one, whatever changed the book. So whoever
    /// has one already leaves out any with a lower number. The count starts
    /// anew when the book is opened again.
    public let number: Int
    /// `revision.id` has the form the render routes want.
    public let revision: BookRevision
    /// The bytes of project.json and photos.json.
    public let project: Data
    public let photos: Data
    /// What Undo and Redo offer. It can change while the book stays, which is then a book with the revision of the one before.
    public let history: BookHistoryState
    /// The two files are not enough: texts, sources or the template are others, which are read from the folder. So the app has the
    /// queue save first (`EditQueue.saveNow`). A photo is no reason, whichever file it is: whoever follows the photos says how they are.
    public let needsReload: Bool
    public let snapshot: BookSnapshot

    public static func == (a: FollowerBook, b: FollowerBook) -> Bool {
        a.number == b.number && a.revision == b.revision && a.project == b.project && a.photos == b.photos && a.history == b.history && a.needsReload == b.needsReload
    }

    init(_ snapshot: BookSnapshot, _ history: BookHistoryState, number: Int, needsReload: Bool) {
        (revision, project, photos) = (snapshot.revision, snapshot.project, snapshot.photos)
        (self.number, self.history, self.needsReload, self.snapshot) = (number, history, needsReload, snapshot)
    }
}

/// An expectation of a request is not met.
struct PlaceChanged: Error {}
/// The book was to be started, and has spreads.
struct NotEmpty: Error {}

/// Why an edit was not carried out.
public struct EditRefusal: Error, Equatable, Sendable {
    /// For the program: the code of a `CommandError`, or one of those below.
    public let code: String
    /// For the user, in whole sentences.
    public let message: String
    /// What the user can do about it, if there is something.
    public let suggestion: String?
    /// For the log, where the message leaves something out.
    public let detail: String?
    /// What the rules said, word for word, if it was they who refused: for whoever wrote the operations.
    public private(set) var command: CommandError?

    /// The edit was chosen against an older book (`EditRequest.StaleRule.refuse`).
    public static let stale = "STALE_REVISION"
    /// The place the edit was meant for holds something else now (`EditRequest.StaleRule.applyIf`).
    public static let changed = "PLACE_CHANGED"
    /// The book is closed, or is being closed.
    public static let closed = "BOOK_CLOSED"
    /// The id of the request is that of another one, which was asked before.
    public static let reused = "OPERATION_ID_REUSED"
    /// The template of the book cannot be read, or is still being read, so no edit can be judged.
    public static let template = "TEMPLATE_UNAVAILABLE"
    /// The request was answered too long ago for the answer to be remembered.
    public static let answered = "ALREADY_ANSWERED"
    /// The request had not come when its sender asked for the answer (`EditQueue.answer(to:)`). The page knows this one (mac/web/sheet/edits.ts).
    public static let notMade = "NOT_MADE"
    /// The book is in a format of ImageFlow 1.1, and the user has not said yet whether it may be converted (`BookSession.convert`).
    public static let conversionRequired = "CONVERSION_REQUIRED"
    /// The same, and they have said that it may not.
    public static let conversionDeclined = "CONVERSION_DECLINED"
    /// Another reason of the session or the rules.
    public static let failed = "EDIT_FAILED"

    static let general = "ImageFlow could not carry out this change. The book was not changed."
    init(_ code: String, _ message: String, suggestion: String? = nil, detail: String? = nil) {
        (self.code, self.message, self.suggestion, self.detail) = (code, message, suggestion, detail)
    }
    public init(_ error: Error) {
        self.init(words: error)
        command = error as? CommandError
    }
    private init(words error: Error) {
        let general = Self.general
        switch error {
        case is PlaceChanged: self.init(Self.changed, "What you changed holds another photo or text or has another layout now. The change was not made.")
        case is NotEmpty: self.init(Self.changed, "This book has spreads by now. The change was not made.")
        // The words for a malformed operation are for whoever wrote it.
        case let error as CommandError where error.code == "INVALID_OPERATION": self.init(error.code, general, detail: error.message)
        // What the user chose from a list that has moved on. The command says it for whoever looks into the book.
        case let error as CommandError where error.code == "ITEM_NOT_FOUND": self.init(error.code, "This is no longer there. The change was not made.", detail: error.message)
        case let error as CommandError: self.init(error.code, error.message)
        case let error as BookError:
            let code = switch error {
            case .staleRevision: Self.stale
            case .closed: Self.closed
            case .conversionUndecided: Self.conversionRequired
            case .conversionDeclined: Self.conversionDeclined
            default: Self.failed
            }
            self.init(code, error.localizedDescription, suggestion: error.recoverySuggestion)
        case let error as DocumentError: self.init(Self.failed, general, detail: error.localizedDescription)
        case let error as TemplateDeclarationsError:
            self.init(Self.template, error.localizedDescription, suggestion: error.recoverySuggestion, detail: error.failureReason)
        default: self.init(Self.failed, general, detail: String(describing: error))
        }
    }
}

extension FollowerBook {
    /// Whether an edit changed more than can be taken from the two files: they say the
    /// layout, the title and settings, how photos are described, and that sources are gone; what was loaded of the others stays as it was.
    /// If the rules cannot say what changed, everything is read again.
    static func needsReload(_ paths: [String], from before: BookSnapshot, to after: BookSnapshot, _ rules: SwiftBookRules) async -> Bool {
        if paths.contains(where: { $0 != "project.json" && $0 != "photos.json" && !$0.hasPrefix("photos/") }) { return true }
        guard paths.contains(where: { !$0.hasPrefix("photos/") }) else { return false }
        guard let (old, new) = try? await rules.books(before, after) else { return true }
        let change = LiveChange(from: old, to: new)
        if change.fields.contains(where: { $0.key == "template" }) { return true }
        return change.sources.contains { source in
            guard let entry = source.entry else { return false }
            guard source.kind == .photos else { return true }
            return old.photos[source.id].map(reference) != entry.record.map(reference)
        }
    }
    /// The entry of a photo without its description (`photoMetadata`).
    private static func reference(_ photo: Record) -> Record {
        (["title", "caption", "credit", "altText"] as [ExactString]).reduce(photo) { $0.removing([$1]) }
    }
}
