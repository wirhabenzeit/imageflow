import XCTest
@testable import ImageFlowBook

/// Waits for `call`, which a test that is right ends soon; one that is wrong fails instead of hanging.
private func patiently<Value: Sendable>(_ call: RulesCall<Value>, _ what: @autoclosure () -> String, _ file: StaticString, _ line: UInt) async throws -> Value {
    let limit = Task { try await Task.sleep(nanoseconds: 60_000_000_000); call.end(.failure(BookError.rulesSilent)) }
    defer { limit.cancel() }
    do { return try await call.answer() } catch {
        XCTFail(what(), file: file, line: line)
        throw error
    }
}

/// Time that passes when a test says so.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var now: TimeInterval = 0
    /// Until when each timer runs, and who waits for it, which may be later than its start.
    private var timers: [UUID: (until: TimeInterval, wake: CheckedContinuation<Void, Error>?)] = [:]
    private var watchers: [(fits: ([TimeInterval]) -> Bool, seen: RulesCall<Void>)] = []

    var saving: BookSaving { timed(BookSaving()) }
    func timed(_ saving: BookSaving) -> BookSaving {
        var saving = saving
        saving.timer = { [self] in timer($0) }
        return saving
    }
    /// The time that the rules may take, too.
    var savingAndRules: BookSaving {
        var saving = timed(.onRequest)
        saving.rulesTimer = saving.timer
        return saving
    }

    private func timer(_ seconds: TimeInterval) -> @Sendable () async throws -> Void {
        let id = UUID()
        change { timers[id] = (now + seconds, nil) }
        return { [self] in
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { wake in
                    let isOver = lock.withLock { () -> Bool in
                        guard let timer = timers[id] else { return true }
                        timers[id] = (timer.until, wake)
                        return false
                    }
                    // Over, or cancelled; whoever waits looks which.
                    if isOver { wake.resume() }
                }
                try Task.checkCancellation()
            } onCancel: {
                var wake: CheckedContinuation<Void, Error>?
                change { wake = timers.removeValue(forKey: id)?.wake }
                wake?.resume(throwing: CancellationError())
            }
        }
    }

    private func change(_ body: () -> Void) {
        let seen = lock.withLock { () -> [RulesCall<Void>] in
            body()
            let left = remaining
            defer { watchers.removeAll { $0.fits(left) } }
            return watchers.filter { $0.fits(left) }.map(\.seen)
        }
        for one in seen { one.end(.success(())) }
    }
    private var remaining: [TimeInterval] { timers.values.map { (($0.until - now) * 1000).rounded() / 1000 }.sorted() }

    private func wait(_ what: String, _ file: StaticString, _ line: UInt, _ fits: @escaping ([TimeInterval]) -> Bool) async throws {
        let call = RulesCall<Void>()
        let there = lock.withLock { () -> Bool in
            if fits(remaining) { return true }
            watchers.append((fits, call))
            return false
        }
        if there { return }
        try await patiently(call, "no timer \(what); there are \(lock.withLock { remaining })", file, line)
    }
    /// Returns once a timer ends in `seconds` from now.
    func sleeper(for seconds: TimeInterval, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait("for \(seconds)", file, line) { $0.contains(seconds) }
    }
    /// Returns once these are all the timers.
    func only(_ seconds: TimeInterval..., file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait("only for \(seconds)", file, line) { $0 == seconds.sorted() }
    }

    func advance(_ seconds: TimeInterval) {
        var due: [CheckedContinuation<Void, Error>] = []
        change {
            now += seconds
            for (id, timer) in timers.sorted(by: { $0.value.until < $1.value.until }) where timer.until <= now + 1e-6 {
                if let wake = timer.wake { due.append(wake) }
                timers[id] = nil
            }
        }
        for wake in due { wake.resume() }
    }
}

/// Collects a stream, and waits for a value in it.
final class Listener<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Value] = []
    private var ended = false
    private var watchers: [() -> Bool] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<Value>) {
        task = Task { [weak self] in
            for await value in stream { self?.take { $0.values.append(value) } }
            self?.take { $0.ended = true }
        }
    }
    deinit { task?.cancel() }

    private func take(_ change: (Listener) -> Void) {
        lock.withLock {
            change(self)
            watchers.removeAll { $0() }
        }
    }

    /// Private, as it runs behind: what was said just now may not be in it yet. Tests wait for a value, or for the end.
    private var all: [Value] { lock.withLock { values } }
    /// Everything there was, once the stream has ended.
    func rest() async -> [Value] { await task?.value; return all }

    /// The first value from the `start`th on that fits. A stream of `durability` begins with the state before anything was done, all of it safe.
    func first(from start: Int = 0, file: StaticString = #filePath, line: UInt = #line, where fits: @escaping @Sendable (Value) -> Bool) async throws -> Value {
        let call = RulesCall<Value>()
        lock.withLock {
            let check = { [unowned self] () -> Bool in
                if let value = values.dropFirst(start).first(where: fits) { call.end(.success(value)); return true }
                if ended { call.end(.failure(BookError.closed)) }
                return ended
            }
            if !check() { watchers.append(check) }
        }
        return try await patiently(call, "no such value; there were \(all.suffix(6))", file, line)
    }
}

/// Holds the thread of a save at the steps a test names, until the test lets it go on.
final class Gate: @unchecked Sendable {
    enum Arrival: Equatable, Sendable { case at(SaveStep), ended }
    private let arrivals: Listener<Arrival>
    private let seen = Box(0)
    private let report: AsyncStream<Arrival>.Continuation
    private let go = DispatchSemaphore(value: 0)
    private let verdict = Box<Error?>(nil)
    private let holds = Box<@Sendable (SaveStep) -> Bool>({ _ in true })

    init(_ holds: @escaping @Sendable (SaveStep) -> Bool = { _ in true }) {
        let (stream, report) = AsyncStream<Arrival>.makeStream()
        (arrivals, self.report) = (Listener(stream), report)
        self.holds.value = holds
    }

    var probe: @Sendable (SaveStep) throws -> Void {
        { [self] step in
            guard holds.value(step) else { return }
            report.yield(.at(step))
            go.wait()
            if let error = verdict.value { throw error }
        }
    }

    /// Where the save stands next, or that one has ended (`end`).
    func next(file: StaticString = #filePath, line: UInt = #line) async throws -> Arrival {
        defer { seen.value += 1 }
        return try await arrivals.first(from: seen.value, file: file, line: line) { _ in true }
    }
    func end() { report.yield(.ended) }
    /// Lets the save go on, or fail.
    func release(failing error: Error? = nil) { verdict.value = error; go.signal() }
    /// Lets the save go on and holds none from now on.
    func open() { holds.value = { _ in false }; release() }
}

/// An open book of which a test moves the time and hears everything.
struct OpenBook { let session: BookSession, clock: ManualClock, states: Listener<BookDurability>, events: Listener<BookEvent> }

extension BookTestCase {
    func opened(_ folder: URL, rules: any BookRules = TestRules()) async throws -> OpenBook {
        let clock = ManualClock(), session = try await open(folder, rules: rules, saving: clock.saving, outsideChanges: .reportedByHost)
        return OpenBook(session: session, clock: clock, states: Listener(session.durability), events: Listener(session.events))
    }

    /// Whether the volume can exchange two files.
    func exchanges(_ folder: URL) throws -> Bool {
        for name in ["a", "b"] { try write(name, folder, name) }
        defer { for name in ["a", "b"] { unlink(folder.path + "/" + name) } }
        return try BookSaver.exchange(folder.path + "/a", folder.path + "/b") == 0
    }

    /// Closes a book, which is not to wait for the clock: it stands still.
    func closes(_ session: BookSession) async throws -> BookCloseResult {
        try await RulesCall<BookCloseResult>.answer(within: 60) { await session.close() }
    }
}

let noSpace = BookFiles.failure("Writing", "x", ENOSPC)

/// A disk image, connected and removed again. Making one is slow and depends on the machine: only in the full run.
final class TestDisk {
    private static let isStuck = Box(false)
    private let place: URL
    private var image: String { place.path + "/disk.dmg" }
    var mount: String { place.path + "/mount" }

    init(_ kind: String) throws {
        try XCTSkipUnless(isFullRun, "IMAGEFLOW_FULL_TESTS=1 makes disk images")
        place = try TestFolder.of(FileManager.default.temporaryDirectory).appendingPathComponent("disk-" + UUID().uuidString)
        try FileManager.default.createDirectory(atPath: mount, withIntermediateDirectories: true)
        try run("create", "-size", "20m", "-fs", kind, "-volname", "BOOKTEST", image)
        try connect()
    }
    func connect() throws { try run("attach", "-nobrowse", "-mountpoint", mount, image) }
    func disconnect() throws { try run("detach", "-force", mount) }
    deinit {
        try? disconnect()
        try? FileManager.default.removeItem(at: place)
    }

    private func run(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments + ["-quiet"]
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        guard !Self.isStuck.value else { throw XCTSkip("no disk images: hdiutil does not answer") }
        try process.run()
        // When one volume hangs in the system, so does each `hdiutil` until a restart.
        if ended.wait(timeout: .now() + 60) == .timedOut {
            Self.isStuck.value = true
            process.terminate()
            throw XCTSkip("no disk images: hdiutil does not answer")
        }
        guard process.terminationStatus == 0 else { throw XCTSkip("no disk image here (\(arguments[0]))") }
    }
}
