import CryptoKit
import Foundation
import ImageFlowBookCore
import XCTest
@testable import ImageFlowAgentTools
@testable import ImageFlowAgents
@testable import ImageFlowLibrary

/// The agents' tools for the library: their answers, and what must not get in or out.
final class LibraryToolsTests: LibraryTestCase {
    private var trust: LibraryTrust { LibraryTrust(file: work.appendingPathComponent("trust.json")) }
    private var book: URL { work.appendingPathComponent("Book.imageflow", isDirectory: true) }
    /// The library has a built-in `starter 1.0.0`.
    private func tools(isOwn: @escaping @Sendable (String) -> Bool = { _ in false }) throws -> (LibraryTools, TemplateLibrary) {
        if !FileManager.default.fileExists(atPath: work.appendingPathComponent("app").path) { try template("app/starter/template", id: "starter") }
        let library = library(builtIns: [.init(folder: work.appendingPathComponent("app/starter/template"), bookName: nil)])
        return (LibraryTools(library, trust, isOwn: isOwn), library)
    }
    private func bookHas(_ id: String, _ version: String, _ more: String = "") throws {
        try? FileManager.default.removeItem(at: book)
        try template("Book.imageflow/template", id: id, version: version, more: more)
    }
    @discardableResult
    private func save(_ tools: LibraryTools, _ replaceHash: String? = nil) async throws -> SaveTemplateToLibraryResult {
        try checked(await tools.save(SaveTemplateToLibraryArguments(project: "p", replaceHash: replaceHash), book: book))
    }
    /// As an agent gets it: in the form of the contract.
    private func checked<Result: AgentResult>(_ result: Result) throws -> Result {
        XCTAssertEqual(try AgentValue(encoding: result).decoded(as: Result.self), result)
        return result
    }
    private func assertFails(_ code: String, line: UInt = #line, _ body: () async throws -> Any) async {
        do { _ = try await body(); XCTFail("no error", line: line) } catch { XCTAssertEqual((error as? AgentFailure)?.code, code, "\(error)", line: line) }
    }
    private func hash(_ library: TemplateLibrary, _ id: String = "travel") async -> String { await library.template(id)?.hash ?? "" }

    // MARK: list_library_templates

    func testTheListSaysNothingOfThisMac() async throws {
        let (tools, _) = try tools()
        try bookHas("travel", "1.0.0")
        try await save(tools)
        let listed = try checked(await tools.list()), words = String(decoding: try JSONEncoder().encode(listed), as: UTF8.self)
        XCTAssertEqual(listed.templates.map(\.id), ["starter", "travel"])
        XCTAssertEqual(listed.templates.map(\.source), [.builtIn, .imported])
        XCTAssertFalse(words.contains(work.lastPathComponent))
        // Saving allowed it nothing, and the list says so.
        XCTAssertEqual(listed.templates.map(\.networkTrust), [.builtIn, nil])
        try trust.allow(["https://maps.example"], hash: listed.templates[1].hash, id: "travel", version: "1.0.0")
        let allowed = await tools.list(), (shipped, _) = try self.tools { _ in true }, released = await shipped.list()
        XCTAssertEqual(allowed.templates[1].networkTrust, .allowed)
        XCTAssertEqual(released.templates[1].networkTrust, .builtIn)
    }

    // MARK: save_template_to_library

    func testNewAndNewerOnesAreSavedAtOnce() async throws {
        let (tools, library) = try tools()
        try bookHas("travel", "1")
        let first = try await save(tools)
        XCTAssertEqual(first.status, .saved)
        XCTAssertTrue(first.notice?.contains("does not allow the sites") == true)
        XCTAssertEqual(trust.allowed(first.template.hash ?? ""), [])
        let again = try await save(tools)
        XCTAssertEqual(again.status, .unchanged)
        XCTAssertEqual(again.template, first.template)
        try bookHas("travel", "2")
        let second = try await save(tools)
        XCTAssertEqual(second.status, .replaced)
        XCTAssertEqual(second.replaced?.version, "1")
        XCTAssertEqual(trashed.value.count, 1)
        let now = await hash(library)
        XCTAssertEqual(now, second.template.hash)
    }

    func testAnythingElseNeedsTheHashOfWhatItReplaces() async throws {
        let (tools, library) = try tools(), wrong = String(repeating: "f", count: 64)
        try bookHas("travel", "2")
        try await save(tools)
        let current = await hash(library)
        for (version, more, given, reason) in [("2", "edited", nil, .changed), ("1", "", nil, .older), ("1", "", wrong, .replacedMeanwhile), ("3", "", wrong, .replacedMeanwhile)] as [(String, String, String?, SaveTemplateToLibraryResult.Reason)] {
            try bookHas("travel", version, more)
            let result = try await save(tools, given)
            XCTAssertEqual(result.status, .conflict)
            XCTAssertEqual(result.reason, reason)
            XCTAssertEqual(result.current?.hash, current)
            let still = await hash(library)
            XCTAssertEqual(still, current)
        }
        XCTAssertEqual(trashed.value, [])
        try bookHas("travel", "1")
        let older = try await save(tools, current)
        XCTAssertEqual(older.status, .replaced)

        // One that cannot be loaded now has no version to compare with: it may be a later one.
        let index = library.root.appendingPathComponent("travel/template/index.tsx")
        try Data("broken".utf8).write(to: index)
        try bookHas("travel", "9")
        let unknown = try await save(tools), kept = await hash(library)
        XCTAssertEqual([unknown.status == .conflict, unknown.reason == .changed, unknown.current?.hash == kept], [true, true, true])
        XCTAssertEqual(try String(contentsOf: index, encoding: .utf8), "broken")
        let named = try await save(tools, kept)
        XCTAssertEqual(named.status, .replaced)

        try bookHas("starter", "9")
        let shipped = await hash(library, "starter"), refused = try await save(tools)
        XCTAssertEqual(refused.reason, .builtIn)
        let replaced = try await save(tools, shipped)
        XCTAssertEqual(replaced.status, .replaced)
        let hides = await library.template("starter")?.replacesBuiltIn
        XCTAssertEqual(hides, true)
    }

    func testWhatCannotBeSaved() async throws {
        let (tools, library) = try tools(), files = FileManager.default
        try bookHas("broken", "1")
        await assertFails("TEMPLATE_INVALID") { try await self.save(tools) }

        // A template that is a link, or has one, is not in the book.
        try bookHas("travel", "1")
        let outside = work.appendingPathComponent("outside"), folder = book.appendingPathComponent("template")
        try files.moveItem(at: folder, to: outside)
        try files.createSymbolicLink(at: folder, withDestinationURL: outside)
        await assertFails("AUTHORING_FAILED") { try await self.save(tools) }
        await assertFails("AUTHORING_FAILED") { try await tools.read(ReadLibraryTemplateArguments(template: "starter"), book: self.book) }
        try bookHas("travel", "1")
        try write(["private.ts": "secret"], to: work)
        try files.createSymbolicLink(at: folder.appendingPathComponent("secret.ts"), withDestinationURL: work.appendingPathComponent("private.ts"))
        await assertFails("TEMPLATE_INVALID") { try await self.save(tools) }
        XCTAssertEqual(names(library.root), [])

        // The Trash takes nothing: what is there stays.
        try bookHas("travel", "1")
        try await save(tools)
        let before = await hash(library)
        hasNoTrash.value = true
        try bookHas("travel", "2")
        await assertFails("LIBRARY_SAVE_FAILED") { try await self.save(tools) }
        let after = await hash(library)
        XCTAssertEqual(after, before)
    }

    // MARK: read_library_template

    func testReadingATemplateAndComparingItWithThatOfABook() async throws {
        let shipped = work.appendingPathComponent("app/starter/template")
        try template("app/starter/template", id: "starter")
        try write(["CHANGELOG.md": "# Changes\n", "map.tsx": "export const map = 1;\n", "vendor/modules/a.js": "a", "vendor/modules/b.js": "b"], to: shipped)
        let (tools, _) = try tools()
        try template("Book.imageflow/template", id: "starter")
        try write(["map.tsx": "export const map = 2;\n", "quote.tsx": "", "vendor/modules/a.js": "a", "vendor/modules/b.js": "changed"], to: book.appendingPathComponent("template"))

        let listed = try checked(await tools.read(ReadLibraryTemplateArguments(template: "starter"), book: nil))
        XCTAssertEqual(listed.files, [.init(path: "CHANGELOG.md"), .init(path: "fonts/", files: 1), .init(path: "index.tsx"), .init(path: "map.tsx"), .init(path: "vendor/", files: 2)])
        XCTAssertEqual(listed.changelog, "CHANGELOG.md")
        let compared = try checked(await tools.read(ReadLibraryTemplateArguments(template: "starter"), book: book))
        XCTAssertEqual(compared.files, [.init(path: "CHANGELOG.md", status: .libraryOnly), .init(path: "fonts/", files: 1, status: .same), .init(path: "index.tsx", status: .same),
                                        .init(path: "map.tsx", status: .changed), .init(path: "quote.tsx", status: .bookOnly), .init(path: "vendor/", files: 2, status: .changed)])
        let read = try checked(await tools.read(ReadLibraryTemplateArguments(template: "starter", path: "map.tsx"), book: nil))
        XCTAssertEqual(read.text, "export const map = 1;\n")
        XCTAssertEqual(read.truncated, false)
        XCTAssertEqual(read.sha256, SHA256.hash(data: Data("export const map = 1;\n".utf8)).map { String(format: "%02x", $0) }.joined())
        for (path, code) in [("../secret.ts", "PATH_NOT_ALLOWED"), (".hidden/a.ts", "PATH_NOT_ALLOWED"), ("/etc/a.txt", "PATH_NOT_ALLOWED"), ("vendor/../../../library.json", "PATH_NOT_ALLOWED"),
                             ("photo.jpg", "SOURCE_TYPE_NOT_SUPPORTED"), ("missing.tsx", "SOURCE_NOT_FOUND")] {
            await assertFails(code) { try await tools.read(ReadLibraryTemplateArguments(template: "starter", path: path), book: nil) }
        }
        await assertFails("TEMPLATE_NOT_FOUND") { try await tools.read(ReadLibraryTemplateArguments(template: "nope"), book: nil) }
    }
}
