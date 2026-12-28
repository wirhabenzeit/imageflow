/// When the book is checked by itself, which check a change makes useless, and what is known of a book that was checked
/// before: only that, not how a check is run (`BookJobs`).
///
/// `State` tells apart whatever a report depends on: two books of one state get the same report.
public struct CheckOrder<State: Hashable, Report> {
    /// One check, from the moment it is decided on.
    public struct Run: Equatable {
        public let id: Int
        /// The user asked for it. It always runs, and to its end.
        public let byHand: Bool
        fileprivate let changes: Int
        public fileprivate(set) var state: State?
    }

    /// So many reports are kept, the last ones used.
    static var mostKnown: Int { 8 }

    public private(set) var running: Run?
    /// The report on show.
    public private(set) var report: Report?
    /// The user asked again while a check of theirs ran.
    public private(set) var isAskedAgain = false
    private var dueAt: Double?
    private var changes = 0, lastID = 0
    /// The last one used is the last.
    private var known: [(state: State, report: Report)] = []

    public init() {}

    // MARK: Changes of the book

    /// The book is another one now. A check of the one before that nobody asked for has no use any more.
    public mutating func outdated() {
        changes += 1
        if running?.byHand == false { running = nil }
    }
    /// What the pages of a check may load is less now, so the one that runs is of no use, whoever asked for it. True if the user did: they are given another.
    public mutating func withdrawn() -> Bool {
        let byHand = running?.byHand == true
        changes += 1
        running = nil
        return byHand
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
        return begin(byHand: false)
    }
    /// Begins the check the user asked for. One that runs by itself makes room for it; after one of theirs another follows.
    public mutating func beginByHand() -> Run? {
        guard running?.byHand != true else {
            isAskedAgain = true
            return nil
        }
        isAskedAgain = false
        return begin(byHand: true)
    }
    private mutating func begin(byHand: Bool) -> Run {
        lastID += 1
        let run = Run(id: lastID, byHand: byHand, changes: changes)
        running = run
        return run
    }

    public func isRunning(_ run: Run) -> Bool { running?.id == run.id }

    /// What the check `run` is of. True if that is known from an earlier one, whose report is on show then: the check has ended.
    /// Never for one by hand.
    public mutating func isKnown(_ run: Run, _ state: State?) -> Bool {
        guard isRunning(run) else { return false }
        running?.state = state
        guard !run.byHand, let index = known.firstIndex(where: { $0.state == state }) else { return false }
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

    /// Whoever makes the checks is gone.
    mutating func stopped() { (running, isAskedAgain) = (nil, false) }
}
