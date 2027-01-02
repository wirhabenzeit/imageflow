import Foundation

/// A program that is run to its end for what it prints. Blocks the thread it is called on.
struct ExternalProgram {
    struct Ending {
        /// The exit code, or the signal that ended it.
        var status: Int32
        var isSignal: Bool
        var printed: Data
        var isTimedOut: Bool
    }
    var executable: URL
    var arguments: [String]
    var environment: [String: String] = [:]
    var folder = URL(fileURLWithPath: "/")
    /// In seconds. Then it is killed.
    var timeLimit: Double

    /// Throws when it cannot be started.
    func run() throws -> Ending {
        let process = Process(), pipe = Pipe()
        (process.executableURL, process.arguments, process.environment, process.currentDirectoryURL) = (executable, arguments, environment, folder)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        defer { withExtendedLifetime(pipe) {} }
        let clock = ContinuousClock(), limit = clock.now + .seconds(timeLimit)
        var printed = Data(), buffer = [UInt8](repeating: 0, count: 1 << 16), isOpen = true, isTimedOut = false
        var ended: ContinuousClock.Instant?
        while true {
            if isOpen {
                var wait = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                if poll(&wait, 1, 50) > 0 {
                    let count = read(descriptor, &buffer, buffer.count)
                    if count > 0 {
                        printed.append(contentsOf: buffer[..<count])
                        // There may be more. Its time is looked at all the same.
                        if clock.now < limit { continue }
                    } else if count == 0 || errno != EINTR { isOpen = false }
                }
            } else { usleep(5000) }
            if process.isRunning {
                if clock.now >= limit, !isTimedOut { isTimedOut = true; kill(process.processIdentifier, SIGKILL) }
            } else {
                // Something it started may keep the pipe open.
                if !isOpen || clock.now >= (ended ?? clock.now) + .seconds(1) && ended != nil { break }
                ended = ended ?? clock.now
            }
        }
        return Ending(status: process.terminationStatus, isSignal: process.terminationReason == .uncaughtSignal, printed: printed, isTimedOut: isTimedOut)
    }
}
