#if os(macOS)
import Foundation

/// A program that is run to its end for what it prints. Blocks the thread it is called on.
struct ExternalProgram {
    enum Stream { case output, errors }
    struct Ending {
        /// The exit code, or the signal that ended it.
        var status: Int32
        var isSignal: Bool
        /// The last of what it printed, at most `keep` bytes.
        var printed: Data
        var isTimedOut: Bool
    }
    var executable: URL
    var arguments: [String]
    var environment: [String: String] = [:]
    var folder = URL(fileURLWithPath: "/")
    var reading = Stream.output
    var keep = Int.max
    /// In seconds. Then it gets `signal`, and SIGKILL if that does not end it within ten.
    var timeLimit: Double
    var signal = SIGKILL

    /// Throws when it cannot be started.
    func run() throws -> Ending {
        let process = Process(), pipe = Pipe()
        (process.executableURL, process.arguments, process.environment, process.currentDirectoryURL) = (executable, arguments, environment, folder)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = reading == .output ? pipe : FileHandle.nullDevice
        process.standardError = reading == .errors ? pipe : FileHandle.nullDevice
        try process.run()
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        defer { withExtendedLifetime(pipe) {} }
        let clock = ContinuousClock(), limit = clock.now + .seconds(timeLimit)
        var printed = Data(), buffer = [UInt8](repeating: 0, count: 1 << 16), isOpen = true, isTimedOut = false, isKilled = false
        var ended: ContinuousClock.Instant?
        while true {
            if isOpen {
                var wait = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                if poll(&wait, 1, 50) > 0 {
                    let count = read(descriptor, &buffer, buffer.count)
                    if count > 0 {
                        printed.append(contentsOf: buffer[..<count])
                        if printed.count > keep { printed = Data(printed.suffix(keep)) }
                        // There may be more. Its time is looked at all the same.
                        if clock.now < limit { continue }
                    } else if count == 0 || errno != EINTR { isOpen = false }
                }
            } else { usleep(5000) }
            if process.isRunning {
                if clock.now >= limit, !isTimedOut { isTimedOut = true; kill(process.processIdentifier, signal) }
                if clock.now >= limit + .seconds(10), !isKilled { isKilled = true; kill(process.processIdentifier, SIGKILL) }
            } else {
                // Something it started may keep the pipe open.
                if !isOpen || clock.now >= (ended ?? clock.now) + .seconds(1) && ended != nil { break }
                ended = ended ?? clock.now
            }
        }
        return Ending(status: process.terminationStatus, isSignal: process.terminationReason == .uncaughtSignal, printed: printed, isTimedOut: isTimedOut)
    }
}

/// Runs what blocks away from the threads of Swift's tasks.
func inBackground<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try work() }) }
    }
}
#endif
