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

/// Findings equal those of desktop/typecheck.ts, whose own code makes the expected ones here (service-types.mjs).
final class ServiceTypesTests: XCTestCase {
    private struct Answer: Decodable {
        struct Diagnostic: Decodable {
            struct Location: Decodable { var path: String?; var line, column: Int? }
            struct Details: Decodable { var typescriptCode: Int }
            var code, message: String
            var details: Details?
            var location: Location?
        }
        var diagnostics: [Diagnostic]
        var totalDiagnostics: Int
        var elapsedMs: Double
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("template-types-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func service(_ books: [URL]) throws -> [Answer] {
        let places = ["/opt/homebrew/bin", "/usr/local/bin"] + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        guard let node = places.map({ $0 + "/node" }).first(where: FileManager.default.isExecutableFile) else { throw XCTSkip("No node: findings were not compared.") }
        let results = try temporaryFolder(), process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = [repository.appendingPathComponent("mac/Tests/TemplateCompilerTests/service-types.mjs").path, results.path] + books.map(\.path)
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return try books.indices.map { try JSONDecoder().decode(Answer.self, from: Data(contentsOf: results.appendingPathComponent("\($0).json"))) }
    }

    private struct Difference: Equatable { var book, service, here: String }

    /// Checks each book both ways, and answers what differs: the place and number of a finding, or only its words.
    private func compare(_ books: [(name: String, folder: URL)], isQuiet: Bool = false) async throws -> (findings: [Difference], words: [Difference]) {
        let checker = try typeChecker(), answers = try service(books.map(\.folder))
        var findings: [Difference] = [], words: [Difference] = []
        for (book, answer) in zip(books, answers) {
            let started = Date(), here: [(String, String)], total: Int
            do {
                let report = try await checker.check(TemplateSnapshot(folder: book.folder.appendingPathComponent("template")))
                here = report.problems.map { ("\($0.path ?? "-"):\($0.line ?? 0):\($0.column ?? 0) \($0.code)", $0.message) }
                total = report.total
            } catch let failure as TemplateTypeCheckFailure { (here, total) = ([(failure.code, failure.localizedDescription)], 1) }
            let there = answer.diagnostics.map { found in
                (found.details.map { "\(found.location?.path ?? "-"):\(found.location?.line ?? 0):\(found.location?.column ?? 0) \($0.typescriptCode)" } ?? found.code, found.message)
            }
            print("\(book.name): \(here.count) of \(total) findings here in \(Int(Date().timeIntervalSince(started) * 1000)) ms, \(there.count) of \(answer.totalDiagnostics) in the service in \(Int(answer.elapsedMs)) ms")
            if here.map(\.0) != there.map(\.0) || total != answer.totalDiagnostics {
                let (mine, theirs) = (Set(here.map(\.0)), Set(there.map(\.0)))
                findings.append(.init(book: book.name, service: there.map(\.0).filter { !mine.contains($0) }.joined(separator: ", "), here: here.map(\.0).filter { !theirs.contains($0) }.joined(separator: ", ")))
            }
            for one in here { if let other = there.first(where: { $0.0 == one.0 }), !there.contains(where: { $0 == one }) { words.append(.init(book: book.name + " " + one.0, service: other.1, here: one.1)) } }
        }
        return (findings, words)
    }

    /// Books of a few lines each; `outside.ts` is beside `template/`.
    private func books(_ templates: [(String, [String: String])]) throws -> [(name: String, folder: URL)] {
        let work = try temporaryFolder()
        return try templates.enumerated().map { i, template in
            let folder = work.appendingPathComponent("book \(i)")
            for (path, text) in template.1.merging(["../outside.ts": "declare const secretOutside: string;"], uniquingKeysWith: { $1 }) {
                let file = folder.appendingPathComponent("template/" + path).standardizedFileURL
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: file)
            }
            return (template.0, folder)
        }
    }

    func testTheSampleAndCompatibilityBooks() async throws {
        var found: [(String, URL)] = []
        for place in ["sample", "tests/compat/books"] {
            for name in ["starter", "calendar", "typography"] { found.append((place + "/" + name, repository.appendingPathComponent(place + "/" + name))) }
        }
        let (findings, words) = try await compare(found)
        XCTAssertEqual(findings, [])
        XCTAssertEqual(words, [])
    }

    /// `IMAGEFLOW_TEMPLATE_BOOK=<copy of a book>`: any other book. Only counts are printed, not what its files or findings are called.
    func testAGivenBook() async throws {
        guard let book = ProcessInfo.processInfo.environment["IMAGEFLOW_TEMPLATE_BOOK"] else { throw XCTSkip("No book was given.") }
        let (findings, words) = try await compare([("the given book", URL(fileURLWithPath: book))])
        XCTAssertTrue(findings.isEmpty, "the findings differ")
        print("the given book: \(words.count) findings in other words")
    }

    func testPlantedErrors() async throws {
        let sample = repository.appendingPathComponent("docs/examples/minimal.tsx"), minimal = try String(contentsOf: sample, encoding: .utf8)
        let index = { (text: String) in ["index.tsx": "// ü 👩‍👧\nimport { mm } from 'imageflow';\n" + text + "\nexport default mm;\n"] }
        let packages = ["vendor/types/packages/tiny/package.json": #"{"name":"tiny","version":"1.0.0","exports":{".":{"types":"./index.d.ts"},"./part":{"types":"./part.d.ts"}}}"#,
                        "vendor/types/packages/tiny/index.d.ts": "import type { Other } from 'other'; import type { ReactNode } from 'react'; export declare const double: (n: number) => Other; export declare const node: ReactNode; export type Broken = Missing;",
                        "vendor/types/packages/tiny/part.d.ts": "export declare const part: string;", "vendor/types/packages/tiny/hidden.d.ts": "export declare const hidden: string;",
                        "vendor/types/packages/@types/other/index.d.ts": "export type Other = { value: number };", "vendor/types/packages/@types/other/package.json": #"{"name":"@types/other","types":"index.d.ts"}"#,
                        "vendor/types/packages/@types/ambient/index.d.ts": "declare namespace Ambient { type Point = [number, number] }",
                        "vendor/types/globals.d.ts": "/// <reference path=\"./packages/@types/ambient/index.d.ts\" />\n", "vendor/types/untyped.d.ts": "declare module \"loose\";\n",
                        "vendor/modules/m0.js": "export const x = 1 +;", "vendor/manifest.json": "{}"]
        let planted: [(String, [String: String])] = [
            ("nothing wrong", ["index.tsx": minimal]),
            ("wrong box and requirement", ["index.tsx": minimal.replacingOccurrences(of: "<ctx.PhotoBox id=\"hero\"", with: "<ctx.PhotoBox id=\"heor\"").replacingOccurrences(of: "contract: 1,", with: "contract: 1, requires: ['teleport'],")]),
            ("wrong parameter", index("mm('wrong'); mm(); mm(1, 2); const a: string = mm(1); mm(1).value.toFixed('x');")),
            ("missing property", index("const point: { x: number; y: number } = { x: 1 }; const more: { x: number } = { x: 1, z: 2 }; more.nothing; mm(1).valeu; point.x.y.z;")),
            ("unknown import", index("import { nonexistent, inhc } from 'imageflow'; import { useState } from 'react'; import React from 'react'; React.nothing; nonexistent; inhc; useState;")),
            ("unknown files and packages", index("import a from './nothing'; import b from 'some-package'; import './styles.css'; import './side'; import pic from './assets/a.png'; import 'node:fs'; import '/etc/hosts'; import { x } from './image.gif'; const p: number = pic; a; b; x;").merging(["styles.css": "a {}", "assets/a.png": "x"]) { $1 }),
            ("wrong layout return", index("import { defineLayout } from 'imageflow';\nfunction Layout() { return { a: 1 }; }\nexport const page = <Layout />; export const other = <Missing />; export const none = <div onClick={1} style={{ colour: 'red', width: {} }}>{{}}</div>; defineLayout;")),
            ("the template itself", ["index.tsx": minimal.replacingOccurrences(of: "contract: 1,", with: "contract: 'one', extra: 5,")]),
            ("a helper file", index("import { n, f } from './parts/a'; f(n, 'x');").merging(["parts/a.ts": "export const n: number = 'x';\nexport function f(a: string, b?: number): string { if (a) return a }\nexport const g = (x) => x;\nlet unset: string; unset.length;\nexport let maybe: { a?: { b: string } } = {}; maybe.a.b;"]) { $1 }),
            ("scripts, JSON and text", index("import data from './data.json'; import note from './note.txt'; import { m } from './m.mjs'; import { j } from './j.cjs'; import { t } from './t.mts'; const title: string = data.title; const n: number = note; const o: number = m; const q: string = t; j; title; n; o; q; import bad from './bad.json'; bad;")
                .merging(["data.json": #"{"title":123}"#, "note.txt": "x", "m.mjs": "export const m = 'x'; let z = ;", "j.cjs": "exports.j = 1;", "t.mts": "export const t: number = 'x';", "tsconfig.json": "{ nonsense", "bad.json": "{ a: }"]) { $1 }),
            ("syntax", index("const a = {; if ( { } const b = 'x\nclass { }")),
            ("packages", index("import { double, node } from 'tiny'; import { part } from 'tiny/part'; import { hidden } from 'tiny/hidden'; import loose from 'loose'; const p: Ambient.Point = [1]; double('x').value.a; const s: string = double(1); const q: number = part; node; loose.any; hidden; p; s; q;").merging(packages) { $1 }),
            ("reading outside", ["index.tsx": "/// <reference path=\"../../outside.ts\" />\n/// <reference path=\"../outside.ts\" />\n/// <reference path=\"/etc/hosts\" />\n/// <reference types=\"node\" />\n/// <reference lib=\"nothing\" />\nimport '../outside'; import './../../outside.ts'; secretOutside; process.env; export default {};"]),
            ("declaration copies and globals", ["index.tsx": "import { mm, nonexistent } from 'imageflow'; const shared = 1; export default mm; nonexistent;", "types/imageflow.d.ts": "export const nonexistent: any;", "one.ts": "const twice = 1; var g: string;", "two.ts": "const twice = 2; var g: number;", "own.d.ts": "declare const own: Missing;", "a/types/imageflow.d.ts": "export const x: Nope;"]),
            ("ignored and expected errors", index("// @ts-ignore\nmm('x');\n// @ts-expect-error\nmm(1);\n// @ts-expect-error fine\nmm('x');").merging(["quiet.ts": "// @ts-nocheck\nexport const a: string = 1;"]) { $1 }),
            ("deeper types", index("type Shape = { kind: 'a'; a: number } | { kind: 'b'; b: string }; const s: Shape = { kind: 'a', b: 'x' }; function area(x: Shape): number { switch (x.kind) { case 'a': return x.b; } }\nconst f: (a: { p: { q: string } }) => void = (a: { p: { q: number } }) => {}; enum E { A } const e: E = 'A'; abstract class C { abstract m(): void } new C(); class D extends C {} class I implements Iterable<number> {} area; s; f; e; D; I;\nconst u: unknown = 1; u.x; null!.x; const { missing } = { a: 1 }; [1].map((x: string) => x); for (const c of 5) {} async () => { await 1; for await (const x of [1]) x; }; 1 + {}; 'a' * 2; const k = 1; k = 2; let dup; let dup; undefinedName; this.x; new Promise<string>(r => r(1)); Object.groupBy([1], x => x); [1].at('0'); [3].toSorted();")),
            ("cased and linked", index("import { a } from './Helper'; import { b } from './link'; a; b; const x: string = b;").merging(["helper.ts": "export const a = 1;", "deep/b.ts": "export const b = 1; export const c: string = 2;"]) { $1 }),
            ("too many", index((1...70).map { "export const a\($0): string = \($0);" }.joined(separator: "\n"))),
            ("a link out", index("mm;")), ("a mark at the start", ["index.tsx": "\u{FEFF}const a: string = 1;\r\nconst b: string = 2;\r\nexport default a + b;"]),
            ("too many files", Dictionary(uniqueKeysWithValues: (0...512).map { ("f\($0).ts", "export {}") })),
            ("types that only a type import names", index("import type { A } from 'nowhere'; import type { B } from './nowhere'; import type { Length } from 'imageflow'; const l: Length = { value: '1', unit: 'mm' }; export type C = A | B; l;")),
        ]
        let books = try books(planted), at = { (name: String) in books.first { $0.name == name }!.folder.appendingPathComponent("template") }
        try FileManager.default.createSymbolicLink(atPath: at("cased and linked").appendingPathComponent("link.ts").path, withDestinationPath: "deep/b.ts")
        try FileManager.default.createSymbolicLink(atPath: at("a link out").appendingPathComponent("link.ts").path, withDestinationPath: "../outside.ts")
        let (findings, words) = try await compare(books)
        // All that TypeScript 7 finds otherwise than 5.9, with the same options on the command line too. Another one here is news for mac/README.md.
        let file = "template/index.tsx:"
        XCTAssertEqual(findings, [
            // A side effect import that is not found has a number of its own now.
            .init(book: "unknown files and packages", service: "\(file)3:88 2307, \(file)3:139 2307, \(file)3:157 2307", here: "\(file)3:88 2882, \(file)3:139 2882, \(file)3:157 2882"),
            .init(book: "reading outside", service: "\(file)6:8 2307, \(file)6:29 2307", here: "\(file)6:8 2882, \(file)6:29 2882"),
            // While a field of `defineTemplate` itself is wrong, the functions in it have no types: that is said, and what is wrong inside them only once the field is mended.
            .init(book: "wrong box and requirement", service: "\(file)32:25 2322", here: "\(file)23:15 7031, \(file)28:16 7006"),
            .init(book: "the template itself", service: "\(file)34:81 2339", here: "\(file)23:15 7031, \(file)28:16 7006"),
        ].sorted { a, b in planted.firstIndex { $0.0 == a.book }! < planted.firstIndex { $0.0 == b.book }! })
        XCTAssertEqual(words.map(\.book), [
            // Of several overloads only the last is explained.
            "wrong box and requirement \(file)19:68 2769",
            // The parts of a union or of an `Omit` in another order.
            "unknown import \(file)3:115 2339", "wrong layout return \(file)5:22 2786",
            "the template itself \(file)19:44 2769",
            // The path as the template has it, not that of the book on this Mac.
            "reading outside \(file)1:22 6053", "reading outside \(file)2:22 6053",
        ], words.map { "\($0)" }.joined(separator: "\n"))
    }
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
