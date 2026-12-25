/// What the document service is sent next, so that it shows the book the app edits: only which book, not how it is sent
/// (`ServiceFollower`).
///
/// Books are told apart by their number, which grows with every change (`FollowerBook.number`).
struct FollowOrder: Equatable {
    struct Send: Equatable {
        let number: Int
        /// The service has to read the folder again, which has everything up to this book.
        let reload: Bool
        let approvals: Bool
    }
    enum Step: Equatable {
        case wait
        /// The service reads the folder next: the book has to be there first.
        case save
        case send(Send)
    }

    /// The newest book there is, and the newest the service shows.
    private(set) var newest: Int
    private(set) var shown: Int
    /// Up to here the folder has the book.
    private var saved: Int
    /// A book the service has not read from the folder yet needs that.
    private var reloadDue = false
    /// The book could not be saved. Until it can, the service is sent what two files can tell.
    private var cannotSave = false
    private var approvalsDue = false
    /// What fell due while the service was being sent something, which may have been too early for it. Nil while nothing is sent.
    private var since: Since?
    private struct Since: Equatable { var reload = false, approvals = false }
    /// The service would refuse this one again.
    private var refused: Int?
    /// Why, for the user. Gone once the service has taken a book.
    private(set) var problem: String?
    /// The books the service's drawings are of, by the name of the drawing.
    private var drawings: [String: Int] = [:]

    /// The service has read the folder, which has the book up to `number`.
    init(opened number: Int) { (newest, shown, saved) = (number, number - 1, number) }

    mutating func heard(_ number: Int, needsReload: Bool) {
        guard number > newest else { return }
        newest = number
        guard needsReload else { return }
        reloadDue = true
        since?.reload = true
    }
    mutating func approvalsChanged() {
        approvalsDue = true
        since?.approvals = true
        refused = nil
    }
    /// What the service reads besides the two files is another one: a linked text or parameter file.
    mutating func readAgain() {
        reloadDue = true
        since?.reload = true
        refused = nil
    }
    /// What the last one was refused for is gone.
    mutating func tryAgain() { refused = nil }
    /// The disk has the book up to `number`.
    mutating func saved(_ number: Int) {
        saved = max(saved, number)
        guard cannotSave else { return }
        cannotSave = false
        if refused != nil, reloadDue { refused = nil }
    }
    mutating func couldNotSave() { cannotSave = true }

    func next() -> Step {
        let reloads = reloadDue && !cannotSave
        guard newest > shown || reloads || approvalsDue, newest != refused else { return .wait }
        if reloads && saved < newest { return .save }
        return .send(Send(number: newest, reload: reloads, approvals: approvalsDue))
    }

    /// What is sent is read from here on: what changes later has to be sent again.
    mutating func began() { since = Since() }
    mutating func took(_ sent: Send, drawing: String) {
        shown = max(shown, sent.number)
        if sent.reload { reloadDue = since?.reload ?? false }
        if sent.approvals { approvalsDue = since?.approvals ?? false }
        (refused, problem, since) = (nil, nil, nil)
        drew(drawing, sent.number)
    }
    /// The service keeps what it had. The approvals go with the next book: they may be what it lacks.
    mutating func refused(_ sent: Send, _ problem: String) {
        // With what changed meanwhile it may take the same book.
        refused = since.map { $0 == Since() } ?? true ? sent.number : nil
        (self.problem, since) = (problem, nil)
        approvalsDue = true
    }

    /// Whether the service shows this book or a later one; nil while that is still to be seen. False: it refused the newest one, and is sent nothing more
    /// until something changes.
    func shows(_ number: Int) -> Bool? {
        if shown >= number { return true }
        return newest >= number && next() == .wait ? false : nil
    }

    /// The service has drawn a book again, under another name.
    mutating func drew(_ drawing: String, _ number: Int) {
        if drawings.count > 200 { drawings = drawings.filter { $0.value >= shown } }
        drawings[drawing] = number
    }
    func number(of drawing: String) -> Int? { drawings[drawing] }
    /// Whether an answer about this drawing is of the book on show. One the app has not heard of is newer than all it has.
    func isCurrent(_ drawing: String) -> Bool { drawings[drawing].map { $0 >= shown } ?? true }
}
