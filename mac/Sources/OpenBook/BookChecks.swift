import Foundation
import ImageFlowBookCheck
import ImageFlowBookPages
import ImageFlowConcurrency
import Observation

/// The Book check of an open book: when one is made, the one that runs, and what the last one said. There is one for the book, however many windows show it: each shows this report and this badge, and
/// has its own panel. A window that goes ends nothing here.
@MainActor @Observable
public final class BookChecks {
    private typealias Order = CheckOrder<String, BookReport>

    private let drawings: LocalDrawings, pages: SwiftPages
    /// Has everything that is typed for the book put into it, or throws why not (`BookEditing.prepareForCheck`).
    @ObservationIgnored private let prepare: @MainActor () async throws -> Void
    /// Whether a check that nobody asked for may begin. What it reads of the windows is observed, so a change of it is heard of.
    @ObservationIgnored private let mayBegin: @MainActor () -> Bool
    /// Whether the user edits in the page of a window.
    @ObservationIgnored private let isEditing: @MainActor () -> Bool

    private var order = Order() {
        didSet {
            changes.note()
            lookSoon()
        }
    }
    /// The checks that users asked for and have not got yet.
    private var asked = 0 { didSet { lookSoon() } }
    /// The task of the last check that was begun, until it has answered or was told to stop.
    @ObservationIgnored private var work: (run: Order.Run, task: Task<Void, Never>)?
    @ObservationIgnored private var withdrawals = 0
    @ObservationIgnored private var hasEnded = false
    private let changes = StateChanges()

    init(_ drawings: LocalDrawings, _ pages: SwiftPages, prepare: @escaping @MainActor () async throws -> Void, mayBegin: @escaping @MainActor () -> Bool, isEditing: @escaping @MainActor () -> Bool) {
        (self.drawings, self.pages, self.prepare, self.mayBegin, self.isEditing) = (drawings, pages, prepare, mayBegin, isEditing)
    }

    // MARK: What it said

    /// The last finished report; nil until the first check ends.
    public var report: CheckReport? { order.report?.report }
    public var rows: [BookCheckRow] { order.report?.rows ?? [] }
    public var findings: [CheckFinding] { report?.issues ?? [] }
    /// A check runs, or is being prepared.
    public var checking: Bool { order.running != nil || asked > 0 }
    /// Every place of every problem counts. What is only good to know does not (`BookCheckRow.Level.info`).
    public var errorCount: Int { rows.count(.error) }
    public var warningCount: Int { rows.count(.warning) }
    /// For tests: how many checks were begun whose report was not known.
    @ObservationIgnored public private(set) var made = 0
    /// What the badge says.
    public var badgeText: String {
        guard report != nil else { return "Checking book…" }
        if report?.state == "error", errorCount == 0 { return "Check failed" }
        return rows.countsText
    }

    // MARK: Checks that nobody asked for

    /// How long a book is quiet before it is checked. A check draws the whole book: many times the work of the edit before it, so edits that follow each other within their time share one.
    @ObservationIgnored var quietTimes = (other: 1.0, edits: 4.0)
    @ObservationIgnored private var quiet: DispatchWorkItem?
    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// The book has changed. `drawn` follows.
    func outdated() {
        order.outdated()
        stopUseless()
    }
    /// The book is drawn as it is now, and wants a check.
    func drawn(isEdit: Bool) {
        let wait = isEdit ? quietTimes.edits : quietTimes.other
        order.changed(at: Self.now, quiet: wait)
        stopUseless()
        quiet?.cancel()
        let look = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.look() } }
        quiet = look
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: look)
    }

    /// Begins the check that is due, once the book has been quiet for a moment and no window is in the middle of something: looked at when that moment is over, and when anything has changed that it waits
    /// for.
    private func look() {
        guard !hasEnded, asked == 0, order.isDue(at: Self.now), seesQuietWindows(), let run = order.beginDue(at: Self.now) else { return }
        start(run)
    }
    /// Something that a check waits for has changed. It is looked at once for all that changes together.
    private func lookSoon() {
        guard !isLookDue, !hasEnded else { return }
        isLookDue = true
        DispatchQueue.main.async { [weak self] in
            self?.isLookDue = false
            self?.look()
        }
    }
    @ObservationIgnored private var isLookDue = false

    /// `mayBegin`, and looks again when that may be another answer.
    private func seesQuietWindows() -> Bool {
        guard !isWatching else { return mayBegin() }
        isWatching = true
        let watch = watch
        return withObservationTracking(mayBegin) { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.watch == watch else { return }
                    self.isWatching = false
                    self.lookSoon()
                }
            }
        }
    }
    @ObservationIgnored private var isWatching = false
    @ObservationIgnored private var watch = 0
    /// A window of the book has come or gone: others are to be looked at.
    func windowsChanged() {
        isWatching = false
        watch += 1
        lookSoon()
    }

    // MARK: The check that a user asks for

    /// Checks the book with all that is typed for it in any window. Ends when the report is there. The check that runs will do if it is of this very book, whoever it was begun for. Throws why there is none;
    /// then the last report stays.
    public func checkNow() -> Task<Void, any Error> {
        asked += 1
        return Task {
            defer { asked -= 1 }
            while !hasEnded {
                try await prepare()
                let mark = order.changes, before = withdrawals, inputs = await drawings.inputs(), state = await drawings.checkedState()
                guard !hasEnded else { return }
                let run: Order.Run
                switch order.ask(of: state, inputs: inputs, since: mark) {
                case .begun(let begun):
                    run = begun
                    start(run)
                case .joined(let current): run = current
                // What is typed until it has ended is to be in the next one.
                case .waits(let current):
                    try await end(of: current)
                    continue
                }
                try await end(of: run)
                // One whose sites were taken away says nothing. The user still gets theirs.
                if withdrawals == before { return }
            }
        }
    }
    private func end(of run: Order.Run) async throws { while order.isRunning(run) { try await changes.next() } }

    // MARK: A check

    private func start(_ run: Order.Run) {
        stopUseless()
        work = (run, Task { await check(run) })
    }
    private func check(_ run: Order.Run) async {
        // What a user asked for is prepared. A check that nobody asked for is of the book as it is: it takes no field the keys away, enters nothing and ends nothing. What is entered after it makes the
        // next one due.
        if !run.byHand {
            let inputs = await drawings.inputs(), state = await drawings.checkedState()
            if order.isKnown(run, state, inputs: inputs) { return }
        }
        guard order.isRunning(run) else { return }
        if let report = await drawings.templateReport() { return ended(run, BookReport(report)) }
        guard order.isRunning(run) else { return }
        // The user has begun to edit since: the book is about to be another one.
        if order.running?.byHand == false, isEditing() { return order.postponed(run, at: Self.now) }
        made += 1
        ended(run, await pages.check { await drawings.templateTypes() })
    }
    /// `report`: nil if the check could not be made.
    private func ended(_ run: Order.Run, _ report: BookReport?) {
        // One that was stopped answers too, maybe after the next one has begun.
        guard order.isRunning(run) else { return }
        work = nil
        if let report { order.finished(run, report, isLasting: report.report.isLasting) } else { order.gaveUp(run) }
    }
    /// Ends a check whose report nobody waits for any more.
    private func stopUseless() {
        guard let work, !order.isRunning(work.run) else { return }
        self.work = nil
        work.task.cancel()
    }

    /// The template may not reach its sites any more: the pages of a check that runs could go on doing so (docs/decisions/0006).
    func sitesWithdrawn() {
        withdrawals += 1
        order.withdrawn()
        stopUseless()
    }

    /// An export has drawn the whole book, with its originals: what it found is the Book check of the book in this state. It says nothing of the cover, nor of the template's types, which stay as the last
    /// check had them; where that was of another book, a check follows.
    func printed(_ found: PrintedBook.Finished, of state: String, _ book: Data) async {
        guard let all = try? await ExportReport.exportCheck(found, book: book) else { return }
        let issues = all.findings, isSame = await drawings.checkedState() == state
        let before = isSame ? order.report(of: state) : nil
        let kept = (before?.report.issues ?? []).filter { ($0.stage == "template" || $0.location?.cover == true) && !issues.contains($0) }
        let report = CheckReport(state: "ready", issues: kept.filter { $0.stage == "template" } + issues + kept.filter { $0.stage != "template" })
        order.printed(BookReport(report: report, rows: all.rows.keeping(before?.rows ?? [])), state: before == nil ? nil : state)
        stopUseless()
    }

    /// The book is closed.
    func end() {
        hasEnded = true
        quiet?.cancel()
        order.stopped()
        stopUseless()
    }
}
