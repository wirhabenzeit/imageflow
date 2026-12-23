import Foundation
import XCTest
@testable import ImageFlowTemplateCompiler

/// What happens when the child process does not do its part. All but the last three run without esbuild.
final class HelperTests: XCTestCase {
    private let template = TemplateSnapshot(files: ["index.tsx": Data("import './a'; export default 1".utf8), "a.ts": Data("console.log(1)".utf8)])

    /// Something else in the place of esbuild.
    private func program(_ script: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("helper-" + UUID().uuidString)
        try Data(("#!/bin/sh\n" + script).utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        addTeardownBlock { try FileManager.default.removeItem(at: file) }
        return file
    }
    private let greeting = #"printf '\006\000\000\0000.28.2'"#

    private func failure(_ compiler: EsbuildTemplateCompiler, _ template: (any TemplateFiles)? = nil) async -> (any Error)? {
        do { _ = try await compiler.compile(template ?? self.template); return nil } catch { return error }
    }

    func testAMissingOrOtherProgramIsUnavailable() async throws {
        for program in [URL(fileURLWithPath: "/nowhere/esbuild"), try program(#"printf '\006\000\000\0000.28.1'; cat > /dev/null"#), try program("echo Hello there")] {
            guard case .unavailable? = await failure(EsbuildTemplateCompiler(executable: program)) as? TemplateCompilerFailure else { return XCTFail(program.path) }
        }
    }

    func testAHelperThatEndsOrTalksNonsenseIsAFailureOfTheCompiler() async throws {
        for script in ["exit 1", greeting, greeting + "; read x", greeting + #"; printf '\005\000\000\000\001\000\000\000\077'; cat > /dev/null"#] {
            let error = await failure(EsbuildTemplateCompiler(executable: try program(script)))
            XCTAssertEqual(error as? TemplateCompilerFailure, .stopped, script)
        }
    }

    func testAHelperThatHangsIsEndedAtTheTimeLimit() async throws {
        for script in ["exec sleep 60", greeting + "; trap '' TERM; exec sleep 60"] {
            let started = Date(), pid = Shared<pid_t>()
            var compiler = EsbuildTemplateCompiler(executable: try program(script), timeLimit: 0.3)
            compiler.started = { pid.value = $0 }
            let error = await failure(compiler)
            XCTAssertEqual(error as? TemplateCompilerFailure, .timedOut(seconds: 0.3))
            XCTAssertLessThan(Date().timeIntervalSince(started), 10)
            try await assertEnded(pid)
        }
    }

    func testCancellingEndsTheHelper() async throws {
        let pid = Shared<pid_t>(), running = expectation(description: "running")
        var compiler = EsbuildTemplateCompiler(executable: try program("exec sleep 60"))
        compiler.started = { pid.value = $0; running.fulfill() }
        let task = Task { [compiler, template] in try await compiler.compile(template) }
        await fulfillment(of: [running], timeout: 10)
        task.cancel()
        do { _ = try await task.value; XCTFail("compiled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        try await assertEnded(pid)
    }

    func testAHelperKilledWhileItCompiles() async throws {
        let pid = Shared<pid_t>()
        var compiler = EsbuildTemplateCompiler(executable: try esbuild())
        compiler.started = { pid.value = $0 }
        // It has asked for a file, and is gone when the answer comes.
        let error = await failure(compiler, Asked(template: template) { path in if path == "a.ts" { kill(pid.value!, SIGKILL) } })
        XCTAssertEqual(error as? TemplateCompilerFailure, .stopped)
        // The next one has a helper of its own.
        let bundle = try await compiler.compile(template)
        XCTAssertNotNil(bundle.files["template.js"])
        try await assertEnded(pid)
    }

    func testTheTimeLimitHoldsForTheRealOne() async throws {
        let pid = Shared<pid_t>()
        var compiler = EsbuildTemplateCompiler(executable: try esbuild(), timeLimit: 0.5)
        compiler.started = { pid.value = $0 }
        let error = await failure(compiler, Asked(template: template) { path in if path == "a.ts" { kill(pid.value!, SIGSTOP) } })
        XCTAssertEqual(error as? TemplateCompilerFailure, .timedOut(seconds: 0.5))
        try await assertEnded(pid)
    }

    func testAnImportPutTogetherAtRunTimeIsRefused() async throws {
        let template = TemplateSnapshot(files: ["index.tsx": Data("export const load = (name: string) =>\n  import(`./maps/${name}.ts`);".utf8), "maps/a.ts": Data()])
        let error = await failure(EsbuildTemplateCompiler(executable: try esbuild()), template) as? TemplateCompileError
        XCTAssertEqual(error?.problems.map(\.location), [.init(path: "template/index.tsx", line: 2, column: 10)])
        XCTAssertTrue(error?.problems.first?.suggestion?.contains("Import each file by its name.") == true, error?.message ?? "compiled")
    }

    private func assertEnded(_ pid: Shared<pid_t>, file: StaticString = #filePath, line: UInt = #line) async throws {
        let pid = try XCTUnwrap(pid.value, file: file, line: line)
        for _ in 0..<200 { if kill(pid, 0) != 0 { return }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTFail("The helper still runs.", file: file, line: line)
    }
}

private final class Shared<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var held: Value?
    var value: Value? { get { lock.withLock { held } } set { lock.withLock { held = newValue } } }
}

private struct Asked: TemplateFiles {
    let template: TemplateSnapshot
    let ask: @Sendable (String) -> Void
    var paths: [String] { template.paths }
    func contents(_ path: String) -> Data? { ask(path); return template.contents(path) }
}
