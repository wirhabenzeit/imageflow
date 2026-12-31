#if os(macOS)
import Foundation

/// One run of a program of an agent app, with all it prints. It has one end, whichever comes first: the program ended, its time was up, or the caller was cancelled.
///
/// The end of the output is none of them. What a program starts inherits its pipe, and a login shell or an updater may leave something running that holds it for hours. What the program itself printed
/// is in the pipe when it ends.
///
/// The actor runs on a queue of its own, which is also that of the sources below: they enter it without a hop.
actor ProgramRun {
    struct Output { let status: Int32, text: String }

    private let queue = DispatchSerialQueue(label: "ch.wirhabenzeit.imageflow.program", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private static let longest = 1 << 20
    /// How long a program that was asked to end may take.
    private static let grace: TimeInterval = 1

    private let process = Process(), pipe = Pipe()
    private var reading: DispatchSourceRead?
    private var printed = Data()
    /// Whoever waits for the end; nil once it was told.
    private var waiting: CheckedContinuation<Output, any Error>?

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
        // Until nobody has the other end any more, also after the end of the run: whatever the program left running would be stopped by its next line otherwise. It takes no thread. The pipe is the
        // source's as long.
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
            reading.cancel()
            self.reading = nil
            return false
        }
        if waiting != nil { printed.append(contentsOf: buffer.prefix(min(count, Self.longest - printed.count))) }
        return printed.count < Self.longest
    }

    private func ended() {
        // What it printed last. It has an end also while something else goes on printing.
        while waiting != nil, take() {}
        end(.success(Output(status: process.terminationStatus, text: String(decoding: printed, as: UTF8.self))))
    }

    /// Its time is up. It counts as failed, with what it printed, once it has ended; also if it does not even let itself be killed.
    private func stop() {
        guard waiting != nil else { return }
        terminate()
        queue.asyncAfter(deadline: .now() + 2 * Self.grace) { self.assumeIsolated { $0.end(.failure(AgentAppFailure("The program did not end."))) } }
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
    private func end(_ result: Result<Output, any Error>) {
        waiting?.resume(with: result)
        waiting = nil
        printed = Data()
    }
}
#endif
