#if os(macOS)
import Foundation

/// One run of a program of an agent app, with all it prints. It has one end, whichever comes first: the program ended, its time was up, or the caller was cancelled.
///
/// The end of the output is none of them. What a program starts inherits its pipe, and a login shell or an updater may leave something running that holds it for hours. What the program itself printed
/// is in the pipe when it ends.
///
/// The actor runs on a queue of its own, which is also that of the sources below: they enter it without a hop.
actor ProgramRun {
    /// Whether it ended by itself, in time and with status 0, and what it printed until then.
    struct Output { let succeeded: Bool, text: String }

    private let queue = DispatchSerialQueue(label: "ch.wirhabenzeit.imageflow.program", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private static let longest = 1 << 20
    /// How long a program that was asked to end may take.
    private static let grace: TimeInterval = 1

    private let process = Process(), pipe = Pipe()
    private var reading: DispatchSourceRead?
    private var printed = Data()
    /// Its time was up while it ran. Whatever status it ends with then, it did not do what it was asked: a program may end with 0 when it is told to stop.
    private var isLate = false
    /// How long the output is still read once the run has ended.
    private let lingering: TimeInterval
    /// Whoever waits for the end; nil once it was told.
    private var waiting: CheckedContinuation<Output, any Error>?

    init(lingering: TimeInterval = 5) { self.lingering = lingering }

    /// Once for each run.
    func output(of program: String, _ arguments: [String], _ environment: [String: String], within timeout: TimeInterval) async throws -> Output {
        try await withTaskCancellationHandler {
            // One cancelled later finds the program started: `giveUp` runs on the actor, after this.
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { start(program, arguments, environment, timeout, $0) }
        } onCancel: { Task { await giveUp() } }
    }

    private func start(_ program: String, _ arguments: [String], _ environment: [String: String], _ timeout: TimeInterval, _ continuation: CheckedContinuation<Output, any Error>) {
        process.executableURL = URL(fileURLWithPath: program)
        (process.arguments, process.environment) = (arguments, environment)
        (process.standardInput, process.standardOutput, process.standardError) = (FileHandle.nullDevice, pipe, pipe)
        process.terminationHandler = { [weak self] _ in Task { await self?.ended() } }
        let output = pipe.fileHandleForReading.fileDescriptor
        _ = fcntl(output, F_SETFL, fcntl(output, F_GETFL) | O_NONBLOCK)
        do { try process.run() } catch { return continuation.resume(throwing: error) }
        waiting = continuation
        // Until nobody has the other end any more, or for a while after the end of the run (`end`). It takes no thread. The pipe is the source's as long.
        let reading = DispatchSource.makeReadSource(fileDescriptor: output, queue: queue)
        reading.setEventHandler { self.assumeIsolated { _ = $0.take() } }
        reading.setCancelHandler { [pipe] in try? pipe.fileHandleForReading.close() }
        reading.activate()
        self.reading = reading
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.assumeIsolated { $0.stop() } }
    }

    /// Takes a piece of what is there. Whether there may be more of it to keep.
    @discardableResult
    private func take() -> Bool {
        guard let reading else { return false }
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        let count = Darwin.read(Int32(reading.handle), &buffer, buffer.count)
        if count < 0, errno == EINTR { return true }
        if count < 0, errno == EAGAIN { return false }
        guard count > 0 else {
            // Nobody has the other end.
            close()
            return false
        }
        if waiting != nil { printed.append(contentsOf: buffer.prefix(min(count, Self.longest - printed.count))) }
        return printed.count < Self.longest
    }

    private func close() {
        reading?.cancel()
        reading = nil
    }

    private func ended() {
        // What it printed last. It has an end also while something else goes on printing.
        while waiting != nil, take() {}
        end(.success(Output(succeeded: !isLate && process.terminationStatus == 0, text: text)))
    }

    private var text: String { String(decoding: printed, as: UTF8.self) }

    /// Its time is up. It counts as failed, with what it printed, once it has ended; also if it does not even let itself be killed.
    private func stop() {
        // One that has just ended was in time: `ended` is on its way.
        guard waiting != nil, process.isRunning else { return }
        isLate = true
        terminate()
        queue.asyncAfter(deadline: .now() + 2 * Self.grace) { self.assumeIsolated { $0.end(.success(Output(succeeded: false, text: $0.text))) } }
    }

    private func giveUp() {
        guard waiting != nil else { return }
        end(.failure(CancellationError()))
        terminate()
    }

    private func terminate() {
        guard process.isRunning else { return }
        process.terminate()
        queue.asyncAfter(deadline: .now() + Self.grace) {
            self.assumeIsolated { run in
                // Not every program heeds the first.
                if run.process.isRunning { kill(run.process.processIdentifier, SIGKILL) }
            }
        }
    }

    /// The first counts.
    ///
    /// What the program left running may still print for a while, as the last lines of a start or an installation are. Then its pipe is closed, and its next line stops it unless it ignores SIGPIPE:
    /// otherwise each run of a shell that starts something would leave us a pipe, and the work of reading it, for as long as that runs.
    private func end(_ result: Result<Output, any Error>) {
        guard let waiting else { return }
        waiting.resume(with: result)
        self.waiting = nil
        printed = Data()
        if reading != nil { queue.asyncAfter(deadline: .now() + lingering) { self.assumeIsolated { $0.close() } } }
    }
}
#endif
