import XCTest
@testable import ImageFlowTemplateCompiler

final class TemplateBundleCacheTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")
    override func setUp() { folder = FileManager.default.temporaryDirectory.appendingPathComponent("template-cache-" + UUID().uuidString) }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func bundle(_ script: String = "export default 1", size: Int = 0) -> TemplateBundle {
        TemplateBundle(files: ["template.js": Data(script.utf8), "asset-é-1.png": Data([0, 10, 255, 10]), "empty.css": Data(), "font.woff2": Data(count: size)],
                       urls: ["assets/é.png": "asset-é-1.png"], pictureScopes: ["index.tsx": "ab"], warnings: ["Old packages."])
    }
    private var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    func testABundleComesBackAsItWas() throws {
        let cache = TemplateBundleCache(folder: folder)
        XCTAssertNil(cache.bundle(templateHash: "a", compiler: "one"), "nothing is there yet")
        let stored = try cache.store(bundle(), templateHash: "a", compiler: "one")
        // Another process, or another book with the same template.
        let found = try XCTUnwrap(TemplateBundleCache(folder: folder).bundle(templateHash: "a", compiler: "one"))
        XCTAssertEqual(found.path, stored.path)
        XCTAssertEqual(TemplateBundle(encoded: try Data(contentsOf: found)), bundle())
        XCTAssertEqual(names.count, 1, "nothing half-written is left")
    }

    func testAnotherTemplateOrCompilerMisses() throws {
        let cache = TemplateBundleCache(folder: folder)
        _ = try cache.store(bundle(), templateHash: "a", compiler: "one")
        XCTAssertNil(cache.bundle(templateHash: "b", compiler: "one"))
        XCTAssertNil(cache.bundle(templateHash: "a", compiler: "two"))
    }

    func testTheFingerprintNamesEsbuildAndBothListsOfExports() {
        let fingerprint = EsbuildTemplateCompiler(executable: folder).fingerprint
        for part in ["esbuild " + EsbuildTemplateCompiler.version] + HostModules.runtimeExports + HostModules.reactExports + ["--jsx=automatic"] {
            XCTAssertTrue(fingerprint.contains(part), part)
        }
        XCTAssertEqual(fingerprint, EsbuildTemplateCompiler(executable: folder.appendingPathComponent("elsewhere"), timeLimit: 1).fingerprint)
    }

    func testAnEntryThatIsNotWholeIsNoneAndGoes() throws {
        let cache = TemplateBundleCache(folder: folder), file = try cache.store(bundle(), templateHash: "a", compiler: "one"), whole = try Data(contentsOf: file)
        var other = whole
        other[other.count - 2] ^= 1
        for broken in [Data(), whole.prefix(40), whole.prefix(64), whole.dropLast(), whole + [0], other] {
            try Data(broken).write(to: file)
            XCTAssertNil(TemplateBundle(encoded: Data(broken)))
            XCTAssertNil(cache.bundle(templateHash: "a", compiler: "one"))
            XCTAssertEqual(names, [])
        }
        _ = try cache.store(bundle(), templateHash: "a", compiler: "one")
        XCTAssertNotNil(cache.bundle(templateHash: "a", compiler: "one"))
    }

    func testItStaysWithinItsSizeAndKeepsWhatWasUsedLast() throws {
        let cache = TemplateBundleCache(folder: folder, limit: 25_000)
        func age(_ name: String, _ seconds: Double) throws {
            let file = try XCTUnwrap(cache.bundle(templateHash: name, compiler: "one"))
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -seconds)], ofItemAtPath: file.path)
        }
        for name in ["a", "b"] { _ = try cache.store(bundle(size: 10_000), templateHash: name, compiler: "one") }
        try age("a", 200)
        try age("b", 100)
        // It is used again.
        XCTAssertNotNil(cache.bundle(templateHash: "a", compiler: "one"))
        let left = folder.appendingPathComponent("left.tmp"), running = folder.appendingPathComponent("running.tmp"), other = folder.appendingPathComponent("other.txt")
        for file in [left, running, other] { try Data(count: 50_000).write(to: file) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: left.path)
        _ = try cache.store(bundle(size: 10_000), templateHash: "c", compiler: "one")
        XCTAssertNil(cache.bundle(templateHash: "b", compiler: "one"))
        XCTAssertNotNil(cache.bundle(templateHash: "a", compiler: "one"))
        XCTAssertNotNil(cache.bundle(templateHash: "c", compiler: "one"))
        XCTAssertEqual([left, running, other].map { FileManager.default.fileExists(atPath: $0.path) }, [false, true, true])
        // One that is larger than all the room is still handed over.
        let large = try cache.store(bundle(size: 60_000), templateHash: "d", compiler: "one")
        XCTAssertTrue(FileManager.default.fileExists(atPath: large.path))
        XCTAssertNil(cache.bundle(templateHash: "a", compiler: "one"))
    }

    func testWhatACheckerSaidIsKeptByTemplateAndChecker() throws {
        let cache = TemplateBundleCache(folder: folder), report = TemplateTypeReport(problems: [.init(code: 1, message: "ü", path: "template/a.ts", line: 2, column: 3)], total: 60)
        let file = try cache.store(bundle(), templateHash: "a", compiler: "one")
        try cache.store(report, templateHash: "a", checker: "one")
        XCTAssertEqual(TemplateBundleCache(folder: folder).types(templateHash: "a", checker: "one"), report)
        XCTAssertNil(cache.types(templateHash: "a", checker: "two"))
        XCTAssertNil(cache.types(templateHash: "b", checker: "one"))
        XCTAssertEqual(cache.bundle(templateHash: "a", compiler: "one")?.lastPathComponent, file.lastPathComponent)
        let types = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first { $0.pathExtension == "templatetypes" })
        try Data(contentsOf: types).dropLast().write(to: types)
        XCTAssertNil(cache.types(templateHash: "a", checker: "one"), "one that is not whole")
        XCTAssertFalse(FileManager.default.fileExists(atPath: types.path))
    }

    func testWithoutAHashABundleHasAFileOfItsOwn() throws {
        let cache = TemplateBundleCache(folder: folder)
        let one = try cache.store(bundle("1"), templateHash: nil, compiler: "one"), two = try cache.store(bundle("2"), templateHash: nil, compiler: "one")
        XCTAssertNotEqual(one, two)
        XCTAssertEqual(TemplateBundle(encoded: try Data(contentsOf: one)), bundle("1"))
    }
}
