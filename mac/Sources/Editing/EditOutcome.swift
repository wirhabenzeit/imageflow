import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules

public enum EditOutcome: Sendable {
    case applied(AppliedEdit)
    /// The book was that way already, or there was nothing to undo. The revision is the one before.
    case unchanged(BookRevision, BookHistoryState)
    /// Nothing was changed.
    case refused(EditRefusal)
}

/// A committed edit, with what the app has to pass on. It need not be saved yet.
public struct AppliedEdit: Sendable {
    public let follower: FollowerBook
    /// What Undo and Redo offer now.
    public let history: BookHistoryState
    public var revision: BookRevision { follower.revision }
}

/// The book as the document service has to show it: what the session will save, before it does.
public struct FollowerBook: Equatable, Sendable {
    /// `revision.id` has the form the render routes want.
    public let revision: BookRevision
    /// The bytes of project.json and photos.json.
    public let project: Data
    public let photos: Data
    /// The two files are not enough: texts, sources or the template are others, which the service reads from the folder. So the app has the
    /// queue save first (`EditQueue.saveNow`).
    public let needsReload: Bool

    init(_ snapshot: BookSnapshot, needsReload: Bool) {
        (revision, project, photos, self.needsReload) = (snapshot.revision, snapshot.project, snapshot.photos, needsReload)
    }
    private init(_ book: FollowerBook, needsReload: Bool) { (revision, project, photos, self.needsReload) = (book.revision, book.project, book.photos, needsReload) }

    /// This book for a service that was never sent the one before: a reload that one needed is still needed.
    public func insteadOf(_ skipped: FollowerBook) -> FollowerBook { FollowerBook(self, needsReload: needsReload || skipped.needsReload) }
}

/// Why an edit was not carried out.
public struct EditRefusal: Equatable, Sendable {
    /// For the program: the code of a `CommandError`, or one of those below.
    public let code: String
    /// For the user, in whole sentences.
    public let message: String
    /// What the user can do about it, if there is something.
    public let suggestion: String?
    /// For the log, where the message leaves something out.
    public let detail: String?

    /// The edit was chosen against an older book (`EditRequest.StaleRule.refuse`).
    public static let stale = "STALE_REVISION"
    /// The book is closed, or is being closed.
    public static let closed = "BOOK_CLOSED"
    /// The request was answered too long ago for the answer to be remembered.
    public static let answered = "ALREADY_ANSWERED"
    /// Another reason of the session or the rules.
    public static let failed = "EDIT_FAILED"

    init(_ code: String, _ message: String, suggestion: String? = nil, detail: String? = nil) {
        (self.code, self.message, self.suggestion, self.detail) = (code, message, suggestion, detail)
    }
    init(_ error: Error) {
        let general = "ImageFlow could not carry out this change. The book was not changed."
        switch error {
        // The words for a malformed operation are for whoever wrote it.
        case let error as CommandError where error.code == "INVALID_OPERATION": self.init(error.code, general, detail: error.message)
        case let error as CommandError: self.init(error.code, error.message)
        case let error as BookError:
            let code = error == .staleRevision ? Self.stale : error == .closed ? Self.closed : Self.failed
            self.init(code, error.localizedDescription, suggestion: error.recoverySuggestion)
        case let error as DocumentError: self.init(Self.failed, general, detail: error.localizedDescription)
        case let error as TemplateDeclarationsError: self.init(Self.failed, general, detail: error.localizedDescription)
        default: self.init(Self.failed, general, detail: String(describing: error))
        }
    }
}

extension FollowerBook {
    /// Whether an edit changed more than the service can take from the two files. `withProjectFiles` of desktop/project.ts takes the
    /// layout, the title and settings, how photos are described, and that sources are gone; what it has loaded of the others stays as it was.
    static func needsReload(_ paths: [String], from old: LiveBook, to new: LiveBook) -> Bool {
        if paths.contains(where: { $0 != "project.json" && $0 != "photos.json" }) { return true }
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
