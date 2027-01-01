/// When the book is checked by itself, which check a change makes useless, and what is known of a book that was checked
/// before: only that, not how a check is run (`BookChecks`).
///
/// `State` tells apart whatever a report depends on: two books of one state get the same report.
public struct CheckOrder<State: Hashable, Report> {
    /// One check, from the moment it is decided on.
    public struct Run: Equatable {
        public let id: Int
        /// The user asked for it. It runs to its end, whatever becomes of the book meanwhile.
        public fileprivate(set) var byHand: Bool
        fileprivate let changes: Int
        public fileprivate(set) var state: State?
        /// What tells more exactly than `state` what it reads, as long as it runs (`ask`).
        fileprivate var inputs = ""
    }

    /// So many reports are kept, the last ones used.
    static var mostKnown: Int { 8 }

    public private(set) var running: Run?
    /// The report on show.
    public private(set) var report: Report?
    private var dueAt: Double?
    /// Whoever asks for a check (`ask`) notes it before they look what state the book is in.
    public private(set) var changes = 0
    private var lastID = 0
    /// The last one used is the last.
    private var known: [(state: State, report: Report)] = []

    public init() {}

    // MARK: Changes of the book

    /// The book is another one now. A check of the one before that nobody asked for has no use any more.
    public mutating func outdated() {
        changes += 1
        if running?.byHand == false { running = nil }
    }
    /// What the pages of a check may load is less now, so the one that runs is of no use, whoever asked for it.
    public mutating func withdrawn() {
        changes += 1
        running = nil
    }
    /// The book is another one, and wants a check once nothing has happened for `quiet` seconds.
    public mutating func changed(at now: Double, quiet: Double) {
        outdated()
        dueAt = now + quiet
    }

    // MARK: A check

    public func isDue(at now: Double) -> Bool { dueAt.map { now >= $0 } == true && running == nil }
    /// Begins the check that is due, if one is.
    public mutating func beginDue(at now: Double) -> Run? {
        guard isDue(at: now) else { return nil }
        self.dueAt = nil
        lastID += 1
        let run = Run(id: lastID, byHand: false, changes: changes)
        running = run
        return run
    }
    /// What a user who asks for a check gets.
    public enum Answer: Equatable {
        /// It was begun for them. One that ran by itself and was of another state has made room.
        case begun(Run)
        /// The one that runs is of the same state: it is theirs too, and runs to its end from now on.
        case joined(Run)
        /// One that was asked for before runs, of another state. They ask again when that has ended.
        case waits(Run)
    }
    /// The user asks for a check of the book in this state, looked up when `changes` was `mark`. They are never given what an earlier check said, only one that still runs, and only if that reads the very
    /// same `inputs`: changes that the state does not know of yet, as they are not drawn, are told apart there.
    public mutating func ask(of state: State, inputs: String = "", since mark: Int) -> Answer {
        if let current = running {
            if current.state == state, current.inputs == inputs {
                var shared = current
                shared.byHand = true
                running = shared
                return .joined(shared)
            }
            if current.byHand { return .waits(current) }
        }
        lastID += 1
        let run = Run(id: lastID, byHand: true, changes: mark, state: state, inputs: inputs)
        running = run
        return .begun(run)
    }
    /// The user has begun to edit: the check that was begun by itself is due again once that is over.
    public mutating func postponed(_ run: Run, at now: Double) {
        guard isRunning(run) else { return }
        (running, dueAt) = (nil, now)
    }

    public func isRunning(_ run: Run) -> Bool { running?.id == run.id }

    /// What the check `run` is of. True if that is known from an earlier one, whose report is on show then: the check has ended.
    /// Never for one that the user asked for.
    public mutating func isKnown(_ run: Run, _ state: State?, inputs: String = "") -> Bool {
        guard isRunning(run) else { return false }
        running?.state = state
        running?.inputs = inputs
        guard running?.byHand == false, let index = known.firstIndex(where: { $0.state == state }) else { return false }
        let found = known.remove(at: index)
        known.append(found)
        (running, report) = (nil, found.report)
        return true
    }

    /// The check has a report. `isLasting`: another check of the same book would say the same.
    public mutating func finished(_ run: Run, _ report: Report, isLasting: Bool) {
        guard let current = running, current.id == run.id else { return }
        (running, self.report) = (nil, report)
        guard let state = current.state else { return }
        known.removeAll { $0.state == state }
        // The book changed while a check by hand ran: it may be of either.
        guard isLasting, current.changes == changes else { return }
        known.append((state, report))
        if known.count > Self.mostKnown { known.removeFirst() }
    }

    /// What is known of a book in this state.
    public func report(of state: State) -> Report? { known.last { $0.state == state }?.report }
    /// A print of the book has a report too. `state`: of which book it says all that a check would, which then needs none; nil if a check is to follow.
    /// One by hand goes on.
    public mutating func printed(_ report: Report, state: State?) {
        guard running?.byHand != true else { return }
        self.report = report
        guard let state else { return }
        (running, dueAt) = (nil, nil)
        known.removeAll { $0.state == state }
        known.append((state, report))
        if known.count > Self.mostKnown { known.removeFirst() }
    }

    /// The check could not be made.
    public mutating func gaveUp(_ run: Run) {
        if isRunning(run) { running = nil }
    }

    /// The book is closed.
    public mutating func stopped() { (running, dueAt) = (nil, nil) }
}
