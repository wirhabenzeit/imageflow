#if os(macOS)
import Foundation

/// Checks types with the native TypeScript compiler, as a child process per check that ends with it. The child is given the whole file system it sees with the
/// request (`TypeCheckProgram`) and has no other: every way it has to the disk is turned off as well. It starts with an empty environment and writes nothing.
public struct NativeTypeChecker: TemplateTypeChecker {
    /// The version package.json pins. The compiler's API belongs to one version.
    public static let version = "7.1.2"
    /// To be counted up when `TypeCheckProgram` makes another report of the same template.
    private static let generation = 1

    private let executable: URL
    private let declarations: Loaded
    private let timeLimit: Double
    private let memoryLimit: UInt64
    /// For tests: the child's process ID, once it runs.
    var started: (@Sendable (pid_t) -> Void)?

    /// The time is that of desktop/typecheck.ts, in seconds; the memory is in bytes.
    public init(executable: URL, imageflow: URL, react: URL, csstype: URL, lib: URL, timeLimit: Double = 15, memoryLimit: UInt64 = 1 << 30) {
        // As the compiler finds itself. Foundation would leave out `/private`, where macOS runs an app that was not moved out of its download.
        self.executable = TemplateSnapshot.realPath(executable.path).map { URL(fileURLWithPath: $0) } ?? executable
        declarations = Loaded { try TypeDeclarations(imageflow: imageflow, react: react, csstype: csstype, lib: lib) }
        (self.timeLimit, self.memoryLimit) = (timeLimit, memoryLimit)
    }

    /// What mac/build.sh puts into the app.
    public static func inApp(_ bundle: Bundle = .main) -> NativeTypeChecker {
        let contents = bundle.bundleURL.appendingPathComponent("Contents"), types = contents.appendingPathComponent("Resources/template-types")
        return NativeTypeChecker(executable: contents.appendingPathComponent("Helpers/tsc"), imageflow: types.appendingPathComponent("imageflow"),
                                 react: types.appendingPathComponent("react"), csstype: types.appendingPathComponent("csstype"), lib: types.appendingPathComponent("lib"))
    }

    public var fingerprint: String {
        let options = (try? JSONSerialization.data(withJSONObject: TypeCheckProgram.options, options: .sortedKeys)) ?? Data()
        return ["typescript " + Self.version, "generation \(Self.generation)", String(decoding: options, as: UTF8.self), (try? declarations.get().digest) ?? "none"].joined(separator: "\n")
    }

    public func check(_ template: any TemplateFiles) async throws -> TemplateTypeReport {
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

    private func run(_ template: any TemplateFiles, in child: ChildProcess) throws -> TemplateTypeReport {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw TemplateTypeCheckFailure.unavailable("There is no \(executable.lastPathComponent).") }
        let declarations: TypeDeclarations
        do { declarations = try self.declarations.get() } catch { throw TemplateTypeCheckFailure.unavailable("Its declarations are missing.") }
        let program = try TypeCheckProgram(template, declarations)
        // The compiler looks for its libraries beside itself: there in these files, and on the disk only whether there is a `lib.d.ts`, without which it does not start.
        let beside = executable.deletingLastPathComponent().path
        let files = program.files.merging(declarations.libraries.map { (beside + "/" + $0, $1) }) { $1 }

        let end = Date(timeIntervalSinceNow: timeLimit), watch = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        watch.schedule(deadline: .now(), repeating: .milliseconds(50))
        watch.setEventHandler { [memoryLimit] in
            if Date() >= end { child.end(.timedOut) } else if child.memory > memoryLimit { child.end(.outOfMemory) }
        }
        watch.resume()
        defer { watch.cancel(); child.end(.done) }
        do {
            let noDisk = ["readFile", "fileExists", "directoryExists", "getAccessibleEntries", "realpath", "stat", "writeFile", "removeFile"].map { $0 + ":error" }
            try child.start(executable, ["--api", "-async", "-cwd", "/", "-useCaseSensitiveFileNames", "-callbacks", noDisk.joined(separator: ",")])
            started?(child.pid)
            let server = Server(child: child)
            let snapshot = try server.ask("createSnapshot", [
                "fileSystem": ["kind": "full", "files": files, "symlinks": program.links.mapValues { ["target": $0] }] as [String: Any],
                "createPrograms": [["rootFiles": program.roots, "compilerOptions": TypeCheckProgram.options] as [String: Any]],
            ], Snapshot.self)
            guard let snapshot, let project = snapshot.projects.first else { throw TemplateCompilerFailure.stopped }
            var found: [TypeCheckProgram.Diagnostic] = []
            // What `getPreEmitDiagnostics` puts together.
            for list in ["getConfigFileParsingDiagnostics", "getProgramDiagnostics", "getSyntacticDiagnostics", "getGlobalDiagnostics", "getSemanticDiagnostics"] {
                found += try server.ask(list, ["snapshot": snapshot.snapshot, "project": project.handle], [TypeCheckProgram.Diagnostic].self) ?? []
            }
            // "Cannot find global type 'Array'": it runs without its libraries, and everything it says is wrong.
            guard !found.contains(where: { $0.fileName == nil && $0.code == 2318 }) else { throw TemplateTypeCheckFailure.unavailable("It does not find its libraries.") }
            return TypeCheckProgram.report(found)
        } catch let failure as TemplateCompilerFailure {
            // Ended from here, the child looks as if it had stopped by itself.
            switch child.ending {
            case .timedOut: throw TemplateTypeCheckFailure.timedOut(seconds: timeLimit)
            case .outOfMemory: throw TemplateTypeCheckFailure.outOfMemory
            case .cancelled: throw CancellationError()
            case .done, nil:
                if case .unavailable(let why) = failure { throw TemplateTypeCheckFailure.unavailable(why) }
                throw TemplateTypeCheckFailure.stopped
            }
        }
    }

    private struct Snapshot: Decodable {
        struct Project: Decodable { var handle: Int }
        var snapshot: Int
        var projects: [Project]
    }

    /// The declarations, read when first needed and then kept: they are the app's.
    private final class Loaded: @unchecked Sendable {
        private let lock = NSLock(), read: @Sendable () throws -> TypeDeclarations
        private var value: TypeDeclarations?
        init(_ read: @escaping @Sendable () throws -> TypeDeclarations) { self.read = read }
        func get() throws -> TypeDeclarations {
            try lock.withLock {
                if let value { return value }
                let new = try read()
                value = new
                return new
            }
        }
    }
}

/// The compiler's API server: JSON-RPC, each message with a `Content-Length` header. One question at a time.
private final class Server {
    private let child: ChildProcess
    private var last = 0
    init(child: ChildProcess) { self.child = child }

    private struct Answer<Value: Decodable>: Decodable {
        struct Failure: Decodable { var message: String }
        var id: Int?
        var result: Value?
        var error: Failure?
    }

    /// Nil for `null`. A question it cannot answer is a fault of the checker, not of the template.
    func ask<Value: Decodable>(_ method: String, _ parameters: [String: Any], _: Value.Type) throws -> Value? {
        last += 1
        let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": last, "method": method, "params": parameters])
        try child.send(Data("Content-Length: \(body.count)\r\n\r\n".utf8) + body)
        // It asks nothing itself, since it has no callbacks: the next message is the answer.
        guard let answer = try? JSONDecoder().decode(Answer<Value>.self, from: message()), answer.id == last, answer.error == nil else { throw TemplateCompilerFailure.stopped }
        return answer.result
    }

    private func message() throws -> Data {
        var header: [UInt8] = []
        while !header.suffix(4).elementsEqual("\r\n\r\n".utf8) {
            guard header.count < 1024 else { throw TemplateCompilerFailure.unavailable("It does not answer as the compiler does.") }
            header += try child.read(1)
        }
        let name = "content-length:"
        guard let line = String(decoding: header, as: UTF8.self).lowercased().components(separatedBy: "\r\n").first(where: { $0.hasPrefix(name) }),
              let count = Int(line.dropFirst(name.count).trimmingCharacters(in: .whitespaces)), (0..<1 << 28).contains(count) else {
            throw TemplateCompilerFailure.unavailable("It does not answer as the compiler does.")
        }
        return Data(try child.read(count))
    }
}
#endif
