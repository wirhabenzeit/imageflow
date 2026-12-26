import Foundation
import XCTest
@testable import ImageFlowTemplateCompiler

/// The compiler and the declarations the repository's `npm ci` installs, which mac/build.sh puts into the app.
func typeChecker(timeLimit: Double = 60, memoryLimit: UInt64 = 1 << 30) throws -> NativeTypeChecker {
    let modules = repository.appendingPathComponent("node_modules"), lib = modules.appendingPathComponent("@typescript/typescript-darwin-arm64/lib")
    guard FileManager.default.isExecutableFile(atPath: lib.appendingPathComponent("tsc").path) else { throw XCTSkip("No native TypeScript in the repository's node_modules (run npm ci on an Apple silicon Mac): types were not checked.") }
    return NativeTypeChecker(executable: lib.appendingPathComponent("tsc"), imageflow: repository.appendingPathComponent("authoring"), react: modules.appendingPathComponent("@types/react"),
                             csstype: modules.appendingPathComponent("csstype"), lib: lib, timeLimit: timeLimit, memoryLimit: memoryLimit)
}

func expectFailure(_ expected: TemplateTypeCheckFailure, _ line: UInt = #line, _ body: () async throws -> TemplateTypeReport) async {
    do { let report = try await body(); XCTFail("\(report)", line: line) } catch { XCTAssertEqual(error as? TemplateTypeCheckFailure, expected, "\(error)", line: line) }
}


/// The checker by itself: its limits, and what it may see.
final class TypeCheckerTests: XCTestCase {
    private func template(_ files: [String: String], links: [String: String?] = [:]) -> TemplateSnapshot {
        TemplateSnapshot(files: files.mapValues { Data($0.utf8) }, links: links)
    }
    private let wrong = "import { mm } from 'imageflow';\nmm('x');\n"
    private func isRunning(_ pid: pid_t) async -> Bool {
        for _ in 0..<200 { if kill(pid, 0) != 0 { return false }; try? await Task.sleep(nanoseconds: 10_000_000) }
        return true
    }

    func testAnErrorAndItsPlace() async throws {
        let report = try await typeChecker().check(template(["index.tsx": wrong]))
        XCTAssertEqual(report, TemplateTypeReport(problems: [.init(code: 2345, message: "Argument of type 'string' is not assignable to parameter of type 'number'.", path: "template/index.tsx", line: 2, column: 4)]))
    }

    func testNothingOutsideTheTemplateIsRead() async throws {
        let outside = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("outside-" + UUID().uuidString + ".ts")
        try Data("export const secret = 1; declare global { const secretOutside: string }".utf8).write(to: outside)
        addTeardownBlock { try FileManager.default.removeItem(at: outside) }
        let name = outside.deletingPathExtension().path, up = String(repeating: "../", count: 12)
        let report = try await typeChecker().check(template([
            "index.tsx": "/// <reference path=\"\(outside.path)\" />\nimport { secret } from '\(name)';\nimport { secret as other } from '\(up)\(name.dropFirst())';\nsecretOutside; secret; other;",
            // Nor does the template's own configuration count.
            "tsconfig.json": "{\"compilerOptions\":{\"paths\":{\"*\":[\"\(name)\"]},\"typeRoots\":[\"/\"]}}",
        ]))
        XCTAssertEqual(report.problems.map { [$0.line, $0.code] }, [[1, 6053], [2, 2307], [3, 2307], [4, 2304]])
        await expectFailure(.refused("A template source points outside template/.")) { try await typeChecker().check(template(["index.tsx": ""], links: ["a.ts": nil])) }
        // A link among the saved packages leads nowhere instead.
        let saved = try await typeChecker().check(template(["index.tsx": "export {}"], links: ["vendor/types/packages/a": nil]))
        XCTAssertEqual(saved.total, 0)
    }

    func testTheLimits() async throws {
        let many = Dictionary(uniqueKeysWithValues: (0...512).map { ("\($0).ts", "") })
        for files in [many, ["index.tsx": String(repeating: " ", count: 8 << 20) + "1"]] {
            await expectFailure(.refused("Type checking supports at most 512 source files and 8 MiB of template code.")) { try await typeChecker().check(template(files)) }
        }
        await expectFailure(.refused("Template source directories exceed 32 levels.")) { try await typeChecker().check(template([String(repeating: "a/", count: 33) + "a.ts": ""])) }
        // Types that take for ever, or all the memory there is.
        let endless = "type Grow<T extends unknown[], N> = T['length'] extends N ? T : Grow<[...T, 1], N>;\n" +
            (0..<4000).map { "export type T\($0) = Grow<[], \(900 + $0 % 90)>; export const v\($0): T\($0) = [\($0)];" }.joined(separator: "\n")
        for (time, memory, expected) in [(0.2, UInt64(1) << 40, TemplateTypeCheckFailure.timedOut(seconds: 0.2)), (60, 100 << 20, .outOfMemory)] {
            var checker = try typeChecker(timeLimit: time, memoryLimit: memory)
            let pid = Started()
            checker.started = { pid.set($0) }
            await expectFailure(expected) { try await checker.check(template(["index.tsx": endless])) }
            let isLeft = await isRunning(pid.value)
            XCTAssertFalse(isLeft)
        }
    }

    func testCancelling() async throws {
        var checker = try typeChecker()
        let pid = Started(), running = expectation(description: "running")
        // Held, or it might be done first.
        checker.started = { kill($0, SIGSTOP); pid.set($0); running.fulfill() }
        let task = Task { [checker, template = template(["index.tsx": wrong])] in try await checker.check(template) }
        await fulfillment(of: [running], timeout: 10)
        task.cancel()
        do { _ = try await task.value; XCTFail("checked") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        let isLeft = await isRunning(pid.value)
        XCTAssertFalse(isLeft)
    }

    /// The program and its libraries as mac/build.sh lays them out, in a place whose path has a link in it.
    func testInAnApp() async throws {
        _ = try typeChecker()
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("types-" + UUID().uuidString + ".app"), contents = app.appendingPathComponent("Contents")
        let modules = repository.appendingPathComponent("node_modules"), lib = modules.appendingPathComponent("@typescript/typescript-darwin-arm64/lib"), types = contents.appendingPathComponent("Resources/template-types")
        addTeardownBlock { try FileManager.default.removeItem(at: app) }
        for folder in [contents.appendingPathComponent("Helpers"), types] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try FileManager.default.copyItem(at: lib.appendingPathComponent("tsc"), to: contents.appendingPathComponent("Helpers/tsc"))
        try FileManager.default.createSymbolicLink(atPath: contents.appendingPathComponent("Helpers/lib.d.ts").path, withDestinationPath: "../Resources/template-types/lib/lib.d.ts")
        for (name, from) in [("lib", lib), ("imageflow", repository.appendingPathComponent("authoring")), ("react", modules.appendingPathComponent("@types/react")), ("csstype", modules.appendingPathComponent("csstype"))] {
            try FileManager.default.copyItem(at: from, to: types.appendingPathComponent(name))
        }
        let report = try await NativeTypeChecker.inApp(XCTUnwrap(Bundle(url: app))).check(template(["index.tsx": wrong]))
        XCTAssertEqual(report.problems.map(\.code), [2345])
    }

    func testAProgramThatIsMissingOrAnother() async throws {
        let real = try typeChecker(), lib = repository.appendingPathComponent("node_modules/@typescript/typescript-darwin-arm64/lib"), nowhere = URL(fileURLWithPath: "/nowhere")
        let one = { (program: String, lib: URL) in NativeTypeChecker(executable: URL(fileURLWithPath: program), imageflow: repository.appendingPathComponent("authoring"), react: nowhere, csstype: nowhere, lib: lib) }
        for checker in [one("/nowhere/tsc", lib), one("/bin/cat", nowhere)] {
            do { _ = try await checker.check(template(["index.tsx": wrong])); XCTFail("checked") } catch {
                guard case TemplateTypeCheckFailure.unavailable = error else { return XCTFail("\(error)") }
            }
        }
        XCTAssertTrue(real.fingerprint.hasPrefix("typescript " + NativeTypeChecker.version))
        XCTAssertNotEqual(real.fingerprint, one("/nowhere/tsc", nowhere).fingerprint, "the declarations count")
    }
}
private final class Started: @unchecked Sendable {
    private let lock = NSLock()
    private var held: pid_t = 0
    var value: pid_t { lock.withLock { held } }
    func set(_ pid: pid_t) { lock.withLock { held = pid } }
}
