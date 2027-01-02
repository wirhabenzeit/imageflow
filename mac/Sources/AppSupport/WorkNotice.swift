import Foundation

/// What a notification says of work that has ended or cannot go on by itself. Anyone at the screen can read it, also while it is locked: so no book, photo or folder is named, nor why something failed.
public struct WorkNotice: Equatable, Sendable {
    public let title: String, body: String

    public static let pdfSaved = Self(title: "Export finished", body: "The PDF is saved.")
    public static let proofSaved = Self(title: "Export finished", body: "The proof is saved.")
    public static let proofReady = Self(title: "Proof ready to print", body: "Choose the printer in ImageFlow.")
    public static let pdfHasProblems = Self(title: "Export waits for you", body: "The PDF has problems. Choose in ImageFlow whether to save it.")
    public static let exportFailed = Self(title: "Export failed", body: "No PDF was saved. ImageFlow has the details.")
    public static let printFailed = Self(title: "Printing failed", body: "ImageFlow has the details.")
    public static let synced = Self(title: "Sync finished", body: "Your books are up to date.")
    public static let syncFailed = Self(title: "Sync is not finished", body: "Something could not be synced. ImageFlow tries again by itself.")
    public static func syncWaits(books: Int) -> Self { Self(title: "Sync waits for you", body: books == 1 ? "A book needs a decision of yours." : "\(books) books need a decision of yours.") }
    public static let downloaded = Self(title: "Download finished", body: "The book is on this Mac.")
    public static let downloadFailed = Self(title: "Download failed", body: "The book is not on this Mac. ImageFlow has the details.")
}

/// When work is worth a notification: it took long, the user is in another app by then, and was not told the same since they left.
public struct WorkNoticeRule {
    public enum Kind: Sendable {
        /// What the user waits for.
        case job
        /// Goes on by itself all the time.
        case sync
        public var least: TimeInterval { switch self { case .job: 10; case .sync: 60 } }
    }
    private var running: [String: (kind: Kind, began: Date)] = [:], said: [String: WorkNotice] = [:]
    public init() {}

    public func isRunning(_ id: String) -> Bool { running[id] != nil }
    /// `id`: of one piece of work at a time. One that runs already goes on.
    public mutating func began(_ id: String, _ kind: Kind, at now: Date) { if running[id] == nil { running[id] = (kind, now) } }
    /// Whether to say that it cannot go on without the user.
    public mutating func waits(_ id: String, _ notice: WorkNotice, at now: Date, isInFront: Bool) -> Bool {
        guard let work = running[id], !isInFront, now.timeIntervalSince(work.began) >= work.kind.least, said[id] != notice else { return false }
        said[id] = notice
        return true
    }
    /// Whether to say how it ended. nil: there is nothing to say, as the user has ended it.
    public mutating func ended(_ id: String, _ notice: WorkNotice?, at now: Date, isInFront: Bool) -> Bool {
        defer { running[id] = nil }
        return notice.map { waits(id, $0, at: now, isInFront: isInFront) } ?? false
    }
    /// The user is here and sees for themselves.
    public mutating func cameToFront() { said = [:] }
}
