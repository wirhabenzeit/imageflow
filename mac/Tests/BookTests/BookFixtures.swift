import CryptoKit
import XCTest
@testable import ImageFlowBook

/// Stands in for the document rules: a command is the new contents of files, as JSON.
struct TestRules: BookRules {
    struct Command: Codable {
        var label = "Edit"
        /// null removes the file.
        var files: [String: String?]
        var undoable = true
        /// Appended to the file as it is when the edit's turn comes, so that an edit computed too early shows.
        var append: [String: String] = [:]
        var delay: UInt64 = 0
    }
    struct Refused: LocalizedError { var errorDescription: String? { "The rules refused this." } }
    var replayed: @Sendable (BookStep.Direction) -> Void = { _ in }

    func validate(_ book: BookSnapshot) async throws {
        if String(decoding: book.project, as: UTF8.self).contains("\"rules-refuse\"") { throw Refused() }
    }

    func apply(_ commands: Data, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
        XCTAssertFalse(Thread.isMainThread)
        let command = try JSONDecoder().decode(Command.self, from: commands)
        try await Task.sleep(nanoseconds: command.delay)
        var edits = command.files.mapValues { text in text.map { FileEdit.write(Data($0.utf8)) } ?? .remove }
        for (path, text) in command.append { edits[path] = .write(book.documents[path]! + Data(text.utf8)) }
        return BookChange(edits: edits, label: command.label, undoable: command.undoable, reply: context.facts)
    }

    /// What a non-undoable change did to photos.json stays; everything else goes where the step says.
    func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange {
        replayed(direction)
        return BookChange(edits: (direction == .undo ? step.undo : step.redo).filter { $0.key != "photos.json" }, label: step.label)
    }
}

let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

class BookTestCase: XCTestCase {
    var work: URL!
    var stateRoot: URL { work.appendingPathComponent("persistence") }

    override func setUpWithError() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-book-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        work = URL(fileURLWithPath: try BookFiles.realPath(folder.path), isDirectory: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: work) }

    // MARK: - Books

    static func project(_ title: String, version: Int = 1) -> String {
        """
        {
          "schemaVersion": \(version),
          "title": "\(title)",
          "template": { "id": "test", "version": "1" },
          "unknownToThisVersion": [1.50, "é"],
          "texts": { "intro": "texts/intro.md" },
          "spreads": [{ "id": "one", "definition": "photo" }]
        }

        """
    }
    static let photos = "{ \"one\": { \"path\": \"photos/one.jpg\" } }\n"

    /// A small book of its own; `name` also names the folder.
    func makeBook(_ name: String = "Book.imageflow") throws -> URL {
        let folder = work.appendingPathComponent(name, isDirectory: true)
        for (path, text) in ["project.json": Self.project("Before"), "photos.json": Self.photos, "texts/intro.md": "Hello\n",
                             "texts/old.md": "Old\n", "photos/one.jpg": "not really a photo", "template/index.tsx": "export default {};\n"] {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        return folder
    }

    func open(_ folder: URL, access: BookAccess = .edit, rules: TestRules = TestRules()) async throws -> BookSession {
        try await BookSession.open(folder, stateRoot: stateRoot, rules: rules, access: access)
    }

    @discardableResult
    func edit(_ session: BookSession, _ files: [String: String?], label: String = "Edit", undoable: Bool = true) async throws -> BookCommit {
        try await session.apply(command(files, label: label, undoable: undoable), basedOn: await session.current.snapshot.revision)
    }

    func command(_ files: [String: String?], label: String = "Edit", undoable: Bool = true, append: [String: String] = [:],
                 delay: UInt64 = 0) throws -> Data {
        try JSONEncoder().encode(TestRules.Command(label: label, files: files, undoable: undoable, append: append, delay: delay))
    }

    // MARK: - Files

    func text(_ folder: URL, _ path: String) -> String? {
        (try? Data(contentsOf: folder.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
    }

    func write(_ text: String, _ folder: URL, _ path: String) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(path), options: .atomic)
    }

    /// Every file under a folder, with its digest.
    func contents(_ folder: URL) throws -> [String: String] {
        var found: [String: String] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            let file = folder.appendingPathComponent(path)
            if try BookFiles.isRegular(BookFiles.info(file.path)) { found[path] = BookFiles.digest(try Data(contentsOf: file)) }
        }
        return found
    }

    func stateFolder(_ folder: URL) throws -> URL {
        try XCTUnwrap(try StateFolder(root: stateRoot, book: folder, creating: true)).url
    }

    // MARK: - Errors and events

    func assertThrows<T>(_ expected: BookError, file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> T) async {
        do {
            _ = try await body()
            XCTFail("No error", file: file, line: line)
        } catch { XCTAssertEqual(error as? BookError, expected, "\(error)", file: file, line: line) }
    }

    func error<T>(_ body: () async throws -> T) async -> BookError? {
        do { _ = try await body(); return nil } catch { return error as? BookError }
    }

    /// The first event that `matching` accepts; fails after `seconds`.
    func event<T: Sendable>(_ session: BookSession, within seconds: Double = 10, file: StaticString = #filePath, line: UInt = #line,
                  _ matching: @escaping @Sendable (BookEvent) -> T?) async throws -> T {
        let events = session.events
        let found = await withTaskGroup(of: T?.self) { group in
            group.addTask { for await event in events { if let value = matching(event) { return value } }; return nil }
            group.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); return nil }
            defer { group.cancelAll() }
            return await group.next()!
        }
        return try XCTUnwrap(found, "no such event", file: file, line: line)
    }
}

/// Something a test's probe notes from the thread the save runs on.
final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

struct Injected: Error {}
