#if os(macOS)
import Foundation

/// Compiles with the native esbuild binary, as a child process per compile that ends with it. The child gets every file
/// from here over its stdin: it is told of a folder that does not exist, starts with an empty environment and writes nothing.
public struct EsbuildTemplateCompiler: TemplateCompiler {
    /// The version package.json pins. What the child and this process say to each other belongs to one version.
    public static let version = "0.28.2"

    /// To be counted up when `TemplateResolver` or `BundleAssembly` make another bundle of the same template.
    private static let generation = 1
    public let fingerprint = (["esbuild " + version, "generation \(generation)"] + EsbuildBuild.flags + HostModules.all).joined(separator: "\n")

    private let executable: URL
    private let timeLimit: Double
    /// For tests: the child's process ID, once it runs.
    var started: (@Sendable (pid_t) -> Void)?

    /// `timeLimit` is in seconds; the largest known template takes a fifth of one.
    public init(executable: URL, timeLimit: Double = 30) {
        self.executable = executable
        self.timeLimit = timeLimit
    }

    /// The binary mac/build.sh puts into the app.
    public static func inApp(_ bundle: Bundle = .main) -> EsbuildTemplateCompiler {
        EsbuildTemplateCompiler(executable: bundle.bundleURL.appendingPathComponent("Contents/Helpers/esbuild"))
    }

    public func compile(_ template: any TemplateFiles) async throws -> TemplateBundle {
        let child = Child()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // It waits for the child, which the threads of Swift's tasks must not.
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try run(template, in: child) })
                }
            }
        } onCancel: { child.end(.cancelled) }
    }

    private func run(_ template: any TemplateFiles, in child: Child) throws -> TemplateBundle {
        let build = try EsbuildBuild(template)
        let limit = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        limit.schedule(deadline: .now() + timeLimit)
        limit.setEventHandler { child.end(.timedOut) }
        limit.resume()
        defer { limit.cancel(); child.end(.done) }
        do {
            try child.start(executable, ["--service=" + Self.version, "--ping"])
            started?(child.pid)
            guard String(decoding: try child.packet(), as: UTF8.self) == Self.version else { throw TemplateCompilerFailure.unavailable("It is not esbuild " + Self.version + ".") }
            try child.send(EsbuildPacket(id: 0, isRequest: true, value: build.request))
            while true {
                guard let packet = EsbuildPacket(try child.packet()) else { throw TemplateCompilerFailure.stopped }
                if !packet.isRequest { return try build.bundle(packet.value) }
                let answer = build.answer(packet.value) ?? .object(["errors": .array([])])
                try child.send(EsbuildPacket(id: packet.id, isRequest: false, value: answer))
            }
        } catch let failure as TemplateCompilerFailure {
            // Ended from here, the child looks as if it had stopped by itself.
            switch child.ending {
            case .timedOut: throw TemplateCompilerFailure.timedOut(seconds: timeLimit)
            case .cancelled: throw CancellationError()
            case .done, nil: throw failure
            }
        }
    }
}

/// The child process and its two pipes. `end` may be called from any thread, the rest from one.
private final class Child: @unchecked Sendable {
    enum Ending { case done, timedOut, cancelled }
    private let lock = NSLock()
    private let process = Process(), input = Pipe(), output = Pipe()
    private var isStarted = false
    private var first: Ending?

    var pid: pid_t { process.processIdentifier }
    /// Why it was ended from here, if it was.
    var ending: Ending? { lock.withLock { first } }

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
        try lock.withLock {
            guard first == nil else { throw TemplateCompilerFailure.stopped }
            do { try process.run() } catch { throw TemplateCompilerFailure.unavailable(error.localizedDescription) }
            isStarted = true
        }
    }

    /// Kills it, which ends any wait for it with an end of file. The first reason stays.
    func end(_ reason: Ending) {
        lock.withLock {
            if first == nil { first = reason }
            // Not `terminate`, which a child that hangs may not notice.
            if isStarted, process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    func send(_ packet: EsbuildPacket) throws {
        let descriptor = input.fileHandleForWriting.fileDescriptor
        try packet.encoded.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = write(descriptor, bytes.baseAddress! + sent, bytes.count - sent)
                if count > 0 { sent += count } else if errno != EINTR { throw TemplateCompilerFailure.stopped }
            }
        }
    }

    /// The next packet without its length.
    func packet() throws -> [UInt8] {
        let count = try read(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        // More than any template: what is read is not esbuild's.
        guard count < 1 << 30 else { throw TemplateCompilerFailure.unavailable("It does not answer as esbuild does.") }
        return try read(count)
    }

    private func read(_ count: Int) throws -> [UInt8] {
        let descriptor = output.fileHandleForReading.fileDescriptor
        return try [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
            while filled < count {
                let got = Darwin.read(descriptor, buffer.baseAddress! + filled, count - filled)
                if got > 0 { filled += got } else if got == 0 || errno != EINTR { throw TemplateCompilerFailure.stopped }
            }
        }
    }
}
#endif
