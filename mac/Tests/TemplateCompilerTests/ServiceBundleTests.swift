import Foundation
import XCTest
@testable import ImageFlowTemplateCompiler

let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL

/// The binary the repository's `npm ci` installs, which mac/build.sh puts into the app.
func esbuild() throws -> URL {
    #if arch(arm64)
    let platform = "darwin-arm64"
    #else
    let platform = "darwin-x64"
    #endif
    let binary = repository.appendingPathComponent("node_modules/@esbuild/\(platform)/bin/esbuild")
    guard FileManager.default.isExecutableFile(atPath: binary.path) else { throw XCTSkip("No esbuild in the repository's node_modules (run npm ci): bundles were not compared.") }
    return binary
}

/// Bundles and errors equal those of the document service, whose own code makes the expected ones here (service-bundles.mjs).
final class ServiceBundleTests: XCTestCase {
    private struct Answer: Decodable {
        struct Diagnostic: Decodable {
            struct Location: Decodable { var path: String?; var line, column: Int? }
            var message: String
            var suggestion: String?
            var location: Location?
        }
        var hash: String?
        var urls, pictureScopes: [String: String]?
        var warnings: [String]?
        var message: String?
        var diagnostics: [Diagnostic]?
        var milliseconds: Double?
    }

    private func service(_ books: [URL], results: URL) throws -> [Answer] {
        let places = ["/opt/homebrew/bin", "/usr/local/bin"] + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        guard let node = places.map({ $0 + "/node" }).first(where: FileManager.default.isExecutableFile) else { throw XCTSkip("No node: bundles were not compared.") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = [repository.appendingPathComponent("mac/Tests/TemplateCompilerTests/service-bundles.mjs").path, results.path] + books.map(\.path)
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return try books.indices.map { try JSONDecoder().decode(Answer.self, from: Data(contentsOf: results.appendingPathComponent("\($0)/answer.json"))) }
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("template-compiler-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// Compiles each book both ways. `expectError` says which kind of answer all of them must have.
    private func compare(_ books: [(name: String, folder: URL)], expectError: Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let compiler = EsbuildTemplateCompiler(executable: try esbuild()), results = try temporaryFolder()
        let answers = try service(books.map(\.folder), results: results)
        for (i, (book, answer)) in zip(books, answers).enumerated() {
            XCTAssertEqual(answer.message != nil, expectError, "\(book.name): \(answer.message ?? "no error")", file: file, line: line)
            let started = Date(), template = try TemplateSnapshot(folder: book.folder.appendingPathComponent("template")), read = Date()
            do {
                let bundle = try await compiler.compile(template), seconds = Date().timeIntervalSince(read)
                let folder = results.appendingPathComponent("\(i)/files"), names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
                XCTAssertEqual(bundle.files.keys.sorted(), names.sorted(), book.name, file: file, line: line)
                let differing = try names.filter { try Data(contentsOf: folder.appendingPathComponent($0)) != bundle.files[$0] }
                XCTAssertEqual(differing, [], book.name, file: file, line: line)
                XCTAssertEqual(bundle.urls, answer.urls, book.name, file: file, line: line)
                XCTAssertEqual(bundle.pictureScopes, answer.pictureScopes, book.name, file: file, line: line)
                XCTAssertEqual(bundle.warnings, answer.warnings ?? [], book.name, file: file, line: line)
                XCTAssertEqual(template.templateHash, answer.hash, book.name, file: file, line: line)
                let ms = { (seconds: Double) in Int((seconds * 1000).rounded()) }
                print("\(book.name): \(names.count - differing.count) of \(names.count) files identical, \(bundle.files["template.js"]!.count) bytes of script; read \(ms(read.timeIntervalSince(started))) ms, compiled \(ms(seconds)) ms (service \(Int(answer.milliseconds ?? 0)) ms)")
            } catch let error as TemplateCompileError {
                XCTAssertEqual(error.message, answer.message, book.name, file: file, line: line)
                let expected = (answer.diagnostics ?? []).map { found in
                    TemplateCompileError.Problem(message: found.message, suggestion: found.suggestion, location: found.location.map { .init(path: $0.path!, line: $0.line!, column: $0.column!) })
                }
                // A book without its `index.tsx` is refused before anything is compiled, which here is a problem like any other.
                XCTAssertEqual(error.problems, expected.isEmpty ? [.init(message: answer.message ?? "")] : expected, book.name, file: file, line: line)
            }
        }
    }

    /// Books of a few lines each; `outside` is beside `template/`.
    private func books(_ templates: [(String, [String: String])]) throws -> [(name: String, folder: URL)] {
        let work = try temporaryFolder()
        return try templates.enumerated().map { i, template in
            let folder = work.appendingPathComponent("book \(i)")
            for (path, text) in template.1.merging(["../outside.ts": "export const outside = 1;"], uniquingKeysWith: { $1 }) {
                let file = folder.appendingPathComponent("template/" + path).standardizedFileURL
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: file)
            }
            return (template.0, folder)
        }
    }

    func testBundlesOfTheSampleAndCompatibilityBooks() async throws {
        var found: [(String, URL)] = []
        for place in ["sample", "tests/compat/books"] {
            for name in ["starter", "calendar", "typography"] { found.append((place + "/" + name, repository.appendingPathComponent(place + "/" + name))) }
        }
        // Any other book, such as one of real size: its path is not printed.
        if let book = ProcessInfo.processInfo.environment["IMAGEFLOW_TEMPLATE_BOOK"] { found.append(("the given book", URL(fileURLWithPath: book))) }
        try await compare(found, expectError: false)
    }

    func testBundlesOfWhatTheSamplesDoNotUse() async throws {
        let manifest = """
        {"version":1,"lockfile":"","packages":{"tiny":"1.0.0"},"untyped":["tiny"],"licenses":{},"modules":{"tiny":{"js":"modules/m0.js","css":"modules/m0.css","exports":["default","double"]}}}
        """
        let books = try books([
            ("resolution", [
                "index.tsx": """
                import { RenderedImage } from 'imageflow'; import React, { useState } from 'react';
                import a from './a.js'; import b from './b'; import c from './c/'; import d from './folder'; import own from './packages/own'; import both from './packages/both';
                import json from './data.json'; import withType from './data.json' with { type: 'json' }; import text from './note.txt'; import raw from './note.txt' with { type: 'bytes' };
                import picture from './assets/one.png?inline'; import cased from './CASED'; import { up } from './folder/deep/up'; import styles from './part.module.css';
                import common from './common.cjs';
                export default () => <><RenderedImage draw={() => [a, b, c, d, own, both, json, withType, text, raw, picture, cased, up, styles, common]} />{React.version}{useState}</>;
                export const later = () => import('./later'); export const old = require('./packages/both');
                """,
                "a.ts": "export default 'a.ts' as string", "b.tsx": "export default <p>b</p>", "b/index.tsx": "export default 'not this'", "c/index.ts": "export default 'c'", "c.ts": "export default 'not this'",
                "folder/index.jsx": "export default <i>é \\u00e9 \u{2028}</i>", "folder/deep/up.ts": "export * from '../../c'; export { default as up } from '../../../template/c'",
                "packages/own/package.json": #"{"main":"src/main.js","type":"module"}"#, "packages/own/src/main.ts": "export default 'own'",
                "packages/both/package.json": #"{"main":"./main","module":"./module"}"#, "packages/both/main.js": "module.exports = 'main'", "packages/both/module.js": "export default 'module'",
                "data.json": #"{"a": [1, 2], "b": "ü"}"#, "note.txt": "note\n", "assets/one.png": "one", "cased.ts": "export default 'cased'", "later.ts": "import { mm } from 'imageflow'; export const x = mm(1)",
                "part.module.css": ".red { composes: base from './base.module.css'; color: red }", "base.module.css": ".base { margin: 0 }", "common.cjs": "exports.x = 1",
            ]),
            ("packages and styles", [
                "index.tsx": "import tiny, { double } from 'tiny'; import './styles.css'; export default double(tiny)",
                "styles.css": "@import './more'; .a { background: url(\"./assets/a/two.svg\") } .b { background: url(data:image/png;base64,AAAA) } .c { mask: url(./assets/one.png#x) }",
                "more.css": ".more { color: blue }", "more.ts": "not this", "package.json": "{}",
                "vendor/manifest.json": manifest, "vendor/modules/m0.js": "import { useState } from 'react'; import { x } from './chunk.js'; export { x as default }; export const double = (a) => a * 2 + useState.length;",
                "vendor/modules/chunk.js": "export const x = 21", "vendor/modules/m0.css": ".tiny { color: green }",
                "assets/one.png": "one", "assets/a/two.svg": "<svg/>", "assets/Zebra.JPG": "z", "assets/ü.webp": "u", "assets/b/x/three.png": "3", "assets/b/four.png": "4", "assets/a-b/five.ttf": "5", "assets/c.css": "c", "assets/readme.md": "no",
            ]),
            ("installed packages left in the template", ["index.tsx": "export default 1", "package.json": "{}", "node_modules/x/index.js": "x"]),
        ])
        let linked = books[0].folder.appendingPathComponent("template")
        try FileManager.default.createSymbolicLink(atPath: linked.appendingPathComponent("folder/deep/link.ts").path, withDestinationPath: "../../a.ts")
        try Data("export { default as c } from '../../c'; export { default as up } from './link'".utf8).write(to: linked.appendingPathComponent("folder/deep/up.ts"))
        try await compare(books, expectError: false)
    }

    func testErrorsAndTheirPlaces() async throws {
        let index = { (text: String) in ["index.tsx": "// ü\nimport { mm } from 'imageflow';\n" + text + "\nexport default mm;\n"] }
        let books = try books([
            ("syntax", index("const a = <p>ü {1 + }</p>;")),
            ("syntax in another file", index("import './parts/a'").merging(["parts/a.ts": "export const a = 1;\n\nexport const b: = 2;"]) { $1 }),
            ("syntax in a stylesheet and a data file", index("import './a.json'; import './a.css'").merging(["a.json": "{,}", "a.css": "@import './nothing.css'; a { }"]) { $1 }),
            ("missing file", index("import a from './nothing'; a();")),
            ("missing file from a folder", index("import './parts/a'").merging(["parts/a.ts": "export * from \"../b\";"]) { $1 }),
            ("outside", index("import { outside } from '../outside'; outside();")),
            ("absolute", index("import '/etc/hosts'; import 'file:///etc/hosts'; import 'https://example.com/a.js'")),
            ("unsaved package", index("import thing from 'some-package/part'; import 'node:fs'; thing();")),
            ("package in a stylesheet", index("import './a.css'").merging(["a.css": ".a { background: url(a.png) }"]) { $1 }),
            ("unknown export", index("import { nothingLikeIt } from 'imageflow'; nothingLikeIt();")),
            ("unknown export of a file", index("import { b } from './b'; b();").merging(["b.ts": "export const a = 1"]) { $1 }),
            ("no loader", index("import './notes.md'").merging(["notes.md": "# a"]) { $1 }),
            ("installed package", index("import './node_modules/x/index.js'; import './.hidden/a'; import './.secret'").merging(["node_modules/x/index.js": "", ".hidden/a.ts": "", ".secret.ts": ""]) { $1 }),
            ("wildcard", index("import './*'")),
            ("many", index((1...60).map { "import './missing-\($0)';" }.joined(separator: "\n"))),
            ("no entry", ["other.tsx": ""]),
        ])
        let linked = books[4].folder.appendingPathComponent("template")
        try FileManager.default.createSymbolicLink(atPath: linked.appendingPathComponent("away.ts").path, withDestinationPath: "../outside.ts")
        try Data("import './away'; import './parts/a'".utf8).write(to: linked.appendingPathComponent("index.tsx"))
        try await compare(books, expectError: true)
    }
}
