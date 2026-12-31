import XCTest
import ImageFlowBook
import ImageFlowBookTemplate
@testable import ImageFlowTemplateCompiler

/// An open book whose template was compiled elsewhere.
final class PrecompiledTemplateTests: XCTestCase {
    private struct Rules: BookRules {
        func validate(_ book: BookSnapshot) async throws {}
        func conversion(of book: BookSnapshot) async throws -> BookConversion? { nil }
        func apply(_ edit: BookEdit, to book: BookSnapshot, context: RulesContext) async throws -> BookChange { BookChange(edits: ["project.json": .write(edit.contents)], label: "Edit") }
        func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            BookChange(edits: direction == .undo ? step.undo : step.redo, label: step.label)
        }
    }
    private struct Compiler: TemplateCompiler {
        var fingerprint = "this one"
        func compile(_ template: any TemplateFiles) async throws -> TemplateBundle { PrecompiledTemplateTests.bundle("compiled here") }
    }
    private static func bundle(_ script: String) -> TemplateBundle { TemplateBundle(files: ["template.js": Data(script.utf8)], urls: [:], pictureScopes: [:], warnings: []) }

    private var work = URL(fileURLWithPath: "/"), session: BookSession!
    private var cache: TemplateBundleCache { TemplateBundleCache(folder: work.appendingPathComponent("cache")) }
    private var builtIn: URL { work.appendingPathComponent("built in") }
    private var template: URL { work.appendingPathComponent("Book.imageflow/template") }

    override func setUp() async throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("precompiled-" + UUID().uuidString).resolvingSymlinksInPath()
        for folder in [template, builtIn] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let book = template.deletingLastPathComponent()
        try Data(#"{"schemaVersion":7,"title":"T","template":{"id":"t","version":"1"},"spreads":[]}"#.utf8).write(to: book.appendingPathComponent("project.json"))
        try Data("{}".utf8).write(to: book.appendingPathComponent("photos.json"))
        try Data("one".utf8).write(to: template.appendingPathComponent("index.tsx"))
        session = try await BookSession.open(book, locations: BookLocations(books: work.appendingPathComponent("state")), rules: Rules(), outsideChanges: .watched)
    }
    override func tearDown() async throws {
        await session.abandon(within: 5)
        try FileManager.default.removeItem(at: work)
    }

    private func hash() throws -> String { try XCTUnwrap(TemplateSnapshot(folder: template).templateHash) }
    private func encoded(_ script: String, of hash: String, by compiler: String? = "this one") throws -> Data { try Self.bundle(script).encoded(templateHash: hash, compiler: compiler) }
    /// As sync does.
    @discardableResult private func receive(_ bytes: Data) throws -> Bool { try PrecompiledTemplateBundles(cache: cache).keep(encoded: bytes, templateHash: hash()) }
    private func putBuiltIn(_ bytes: Data) throws { try bytes.write(to: builtIn.appendingPathComponent(hash() + ".templatebundle")) }
    private func onPad() -> BookTemplate { BookTemplate(session, compiler: nil, cache: cache, builtIn: builtIn) }
    private func onMac() -> BookTemplate { BookTemplate(session, compiler: Compiler(), cache: cache, builtIn: builtIn) }
    private func expect(_ script: String, _ template: BookTemplate, compiled: Int = 0, _ line: UInt = #line) async throws {
        let file = try await template.bundle(), bundle = try TemplateBundle(encoded: Data(contentsOf: file))
        XCTAssertEqual(bundle?.files["template.js"], Data(script.utf8), line: line)
        let count = await template.compiled
        XCTAssertEqual(count, compiled, line: line)
    }
    private func expectNone(_ template: BookTemplate, _ expected: TemplateBundleUnavailable, _ line: UInt = #line) async {
        do { _ = try await template.bundle(); XCTFail("a bundle", line: line) } catch { XCTAssertEqual(error as? TemplateBundleUnavailable, expected, line: line) }
        guard case .unavailable(let text) = await template.current() else { return XCTFail("not unavailable", line: line) }
        XCTAssertEqual(text, expected.localizedDescription, line: line)
    }

    func testASyncedOrBuiltInBundleNeedsNoCompiler() async throws {
        try receive(encoded("synced", of: hash()))
        try await expect("synced", onPad())
        try await expect("synced", onMac())
        // The app's own was made for this version of it.
        try putBuiltIn(encoded("built in", of: hash()))
        try await expect("built in", onPad())
        try await expect("built in", onMac())
        let reused = onPad()
        _ = await reused.current()
        let count = await reused.reused
        XCTAssertEqual(count, 1)
    }

    func testWithoutABundleItSaysThatAMacIsNeededUntilOneArrives() async throws {
        let template = onPad()
        await expectNone(template, .notCompiled(templateHash: try hash()))
        XCTAssertTrue(TemplateBundleUnavailable.notCompiled(templateHash: "").localizedDescription.contains("Mac"))
        try receive(encoded("synced", of: hash()))
        try await expect("synced", template)
        // The template changes, and what there is, is of the one before.
        try Data("two".utf8).write(to: self.template.appendingPathComponent("index.tsx"))
        await session.checkOutside()
        await expectNone(template, .notCompiled(templateHash: try hash()))
        try FileManager.default.createSymbolicLink(at: self.template.appendingPathComponent("link.ts"), withDestinationURL: self.template.appendingPathComponent("index.tsx"))
        await session.checkOutside()
        await expectNone(template, .hasNoHash)
    }

    func testABundleOfAnotherTemplateOrADamagedOneIsRefused() async throws {
        let whole = try encoded("synced", of: hash()), other = try encoded("other", of: String(repeating: "b", count: 64)), without = try Self.bundle("none").encoded(templateHash: nil)
        for bytes in [other, without, whole.dropLast(), Data()] {
            XCTAssertFalse(try receive(Data(bytes)))
            try putBuiltIn(Data(bytes))
            await expectNone(onPad(), .notCompiled(templateHash: try hash()))
            XCTAssertTrue(FileManager.default.fileExists(atPath: builtIn.appendingPathComponent(try hash() + ".templatebundle").path), "the app's folder is only read")
        }
        try await expect("compiled here", onMac(), compiled: 1)
        // One that got into the cache under the wrong name, or was damaged there.
        try receive(whole)
        let file = try XCTUnwrap(PrecompiledTemplateBundles(cache: cache).bundle(templateHash: hash()))
        for bytes in [other, whole.dropLast()] {
            try Data(bytes).write(to: file)
            await expectNone(onPad(), .notCompiled(templateHash: try hash()))
        }
    }

    func testAMacCompilesWhatAnotherCompilerMade() async throws {
        for maker in ["an earlier one", nil] {
            try receive(encoded("synced", of: hash(), by: maker))
            try await expect("synced", onPad())
        }
        try await expect("compiled here", onMac(), compiled: 1)
        // From then on its own is there.
        try await expect("compiled here", onMac())
        // It is sent as it is; what came from elsewhere is, too, when there is no other.
        let hash = try hash(), mine = PrecompiledTemplateBundles(cache: cache, compiler: "this one"), third = PrecompiledTemplateBundles(cache: cache, compiler: "a third")
        XCTAssertEqual(mine.encodedBundle(of: hash).flatMap(TemplateBundle.init(encoded:)), Self.bundle("compiled here"))
        XCTAssertEqual(third.encodedBundle(of: hash).flatMap(TemplateBundle.init(encoded:)), Self.bundle("synced"))
        XCTAssertNil(third.bundle(templateHash: hash))
        XCTAssertTrue(third.hasBundle(of: hash))
    }

    func testTheHashOfFilesIsThatOfTheirFolder() throws {
        var files: [String: Data] = [:]
        for path in ["index.tsx", "parts/é.tsx", ".imageflow-sdk/api.json", "node_modules/a/index.js", "parts/.hidden"] {
            let file = template.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            files[path] = Data(path.utf8)
            // By its path: a URL writes the name in another Unicode form.
            XCTAssertEqual(path.withCString { name in template.path.withCString { folder in
                let root = open(folder, O_RDONLY), place = openat(root, name, O_CREAT | O_WRONLY | O_TRUNC, 0o644)
                defer { close(place); close(root) }
                return write(place, name, path.utf8.count)
            } }, path.utf8.count)
        }
        XCTAssertEqual(PrecompiledTemplateBundles(cache: cache).templateHash(of: files), try hash())
        XCTAssertNil(PrecompiledTemplateBundles(cache: cache).templateHash(of: ["a.ts": Data()]))
    }
}
