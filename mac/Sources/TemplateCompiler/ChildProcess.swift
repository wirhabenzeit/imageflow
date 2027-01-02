import Foundation
import ImageFlowTemplateBundles
import Synchronization

/// A helper of the app as a child process with its two pipes and an empty environment. `end` may be called from any thread, the rest from one.
final class ChildProcess: Sendable {
    enum Ending { case done, timedOut, cancelled, outOfMemory }
    private struct State { var isStarted = false, first: Ending? }
    private let state = Mutex(State())
    private let process = Process(), input = Pipe(), output = Pipe()

    var pid: pid_t { process.processIdentifier }
    /// Why it was ended from here, if it was.
    var ending: Ending? { state.withLock { $0.first } }

    func start(_ executable: URL, _ arguments: [String]) throws {
        process.executableURL = executable
        process.arguments = arguments
        process.environment = [:]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Writing to a child that is gone is an error of the write, not the end of this process.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try state.withLock { state in
            guard state.first == nil else { throw TemplateCompilerFailure.stopped }
            do { try process.run() } catch { throw TemplateCompilerFailure.unavailable(error.localizedDescription) }
            state.isStarted = true
        }
    }

    /// Kills it, which ends any wait for it with an end of file. The first reason stays.
    func end(_ reason: Ending) {
        state.withLock { state in
            if state.first == nil { state.first = reason }
            // Not `terminate`, which a child that hangs may not notice.
            if state.isStarted, process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    /// In bytes, as the Activity Monitor counts it; 0 when it is not running.
    var memory: UInt64 {
        state.withLock { state in
            guard state.isStarted, process.isRunning else { return 0 }
            var usage = rusage_info_v4()
            let failed = withUnsafeMutablePointer(to: &usage) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(process.processIdentifier, RUSAGE_INFO_V4, $0) } }
            return failed == 0 ? usage.ri_phys_footprint : 0
        }
    }

    func send(_ data: Data) throws {
        let descriptor = input.fileHandleForWriting.fileDescriptor
        try data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = write(descriptor, bytes.baseAddress! + sent, bytes.count - sent)
                if count > 0 { sent += count } else if errno != EINTR { throw TemplateCompilerFailure.stopped }
            }
        }
    }

    /// Exactly this many bytes.
    func read(_ count: Int) throws -> [UInt8] {
        let descriptor = output.fileHandleForReading.fileDescriptor
        return try [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
            while filled < count {
                let got = Darwin.read(descriptor, buffer.baseAddress! + filled, count - filled)
                if got > 0 { filled += got } else if got == 0 || errno != EINTR { throw TemplateCompilerFailure.stopped }
            }
        }
    }
}
