import Foundation
import ImageFlowConcurrency
import ImageFlowTemplateBundles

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
        let child = ChildProcess()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // It waits for the child, which the threads of Swift's tasks must not.
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try run(template, in: child) })
                }
            }
        } onCancel: { child.end(.cancelled) }
    }

    private func run(_ template: any TemplateFiles, in child: ChildProcess) throws -> TemplateBundle {
        let build = try EsbuildBuild(template)
        return try build.bundle(ask(build.request, in: child, answer: build.answer))
    }

    /// One build. The request may name folders that exist: esbuild then reads those.
    func build(_ request: EsbuildValue, answer: @escaping @Sendable (EsbuildValue) -> EsbuildValue? = { _ in nil }) async throws -> EsbuildValue {
        try await offMain { try ask(request, in: ChildProcess(), answer: answer) }
    }

    private func ask(_ request: EsbuildValue, in child: ChildProcess, answer: (EsbuildValue) -> EsbuildValue?) throws -> EsbuildValue {
        let limit = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        limit.schedule(deadline: .now() + timeLimit)
        limit.setEventHandler { child.end(.timedOut) }
        limit.resume()
        defer { limit.cancel(); child.end(.done) }
        do {
            try child.start(executable, ["--service=" + Self.version, "--ping"])
            started?(child.pid)
            guard String(decoding: try child.packet(), as: UTF8.self) == Self.version else { throw TemplateCompilerFailure.unavailable("It is not esbuild " + Self.version + ".") }
            try child.send(EsbuildPacket(id: 0, isRequest: true, value: request))
            while true {
                guard let packet = EsbuildPacket(try child.packet()) else { throw TemplateCompilerFailure.stopped }
                if !packet.isRequest { return packet.value }
                try child.send(EsbuildPacket(id: packet.id, isRequest: false, value: answer(packet.value) ?? .object(["errors": .array([])])))
            }
        } catch let failure as TemplateCompilerFailure {
            // Ended from here, the child looks as if it had stopped by itself.
            switch child.ending {
            case .timedOut: throw TemplateCompilerFailure.timedOut(seconds: timeLimit)
            case .cancelled: throw CancellationError()
            case .outOfMemory, .done, nil: throw failure
            }
        }
    }
}

private extension ChildProcess {
    /// The next packet without its length.
    func packet() throws -> [UInt8] {
        let count = try read(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        // More than any template: what is read is not esbuild's.
        guard count < 1 << 30 else { throw TemplateCompilerFailure.unavailable("It does not answer as esbuild does.") }
        return try read(count)
    }
    func send(_ packet: EsbuildPacket) throws { try send(packet.encoded) }
}
