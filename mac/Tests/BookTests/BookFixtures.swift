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
        /// Never answers, also not when cancelled.
        var hangs = false
    }
    struct Refused: LocalizedError { var errorDescription: String? { "The rules refused this." } }
    var replayed: @Sendable (BookStep.Direction) -> Void = { _ in }
    /// Whether `validate` hangs now.
    var silent: @Sendable () -> Bool = { false }

    static func hang() async { await withCheckedContinuation { hanging.value.append($0) } }
    /// Kept, since a continuation that is dropped is reported as a mistake.
    private static let hanging = Box<[CheckedContinuation<Void, Never>]>([])

    func validate(_ book: BookSnapshot) async throws {
        if silent() { await Self.hang() }
        if String(decoding: book.project, as: UTF8.self).contains("\"rules-refuse\"") { throw Refused() }
    }

    func apply(_ commands: Data, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
        XCTAssertFalse(Thread.isMainThread)
        let command = try JSONDecoder().decode(Command.self, from: commands)
        if command.hangs { await Self.hang() }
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
    /// Where the books are: `IMAGEFLOW_BOOK_TEST_FOLDER`, to run the tests on another kind of volume, or a temporary folder.
    var work: URL!
    private var local: URL!
    var locations: BookLocations {
        BookLocations(books: local.appendingPathComponent("books"), electronState: local.appendingPathComponent("persistence"),
                      electronApprovals: local.appendingPathComponent("source-access"))
    }

    override func setUpWithError() throws {
        let given = ProcessInfo.processInfo.environment["IMAGEFLOW_BOOK_TEST_FOLDER"].map { URL(fileURLWithPath: $0) }
        (work, local) = (try folder(in: given ?? FileManager.default.temporaryDirectory), try folder(in: FileManager.default.temporaryDirectory))
    }

    private func folder(in parent: URL) throws -> URL {
        let folder = parent.appendingPathComponent("imageflow-book-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return URL(fileURLWithPath: try BookFiles.realPath(folder.path), isDirectory: true)
    }

    override func tearDownWithError() throws {
        for folder in [work!, local!] { try FileManager.default.removeItem(at: folder) }
    }

    // MARK: - Books

    /// The `bookId` of the book made last.
    static var id = ""

    static func project(_ title: String, version: Int = 1, id: String? = BookTestCase.id) -> String {
        """
        {
          "schemaVersion": \(version),
          "title": "\(title)",
        \(id.map { "  \"bookId\": \"\($0)\",\n" } ?? "")\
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
        Self.id = UUID().uuidString.lowercased()
        let folder = work.appendingPathComponent(name, isDirectory: true)
        for (path, text) in ["project.json": Self.project("Before"), "photos.json": Self.photos, "texts/intro.md": "Hello\n",
                             "texts/old.md": "Old\n", "photos/one.jpg": "not really a photo", "template/index.tsx": "export default {};\n"] {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        return folder
    }

    func open(_ folder: URL, access: BookAccess = .edit, rules: TestRules = TestRules(), patience: TimeInterval = 30) async throws -> BookSession {
        try await BookSession.open(folder, locations: locations, rules: rules, access: access, rulesPatience: patience)
    }

    @discardableResult
    func edit(_ session: BookSession, _ files: [String: String?], label: String = "Edit", undoable: Bool = true) async throws -> BookCommit {
        try await session.apply(command(files, label: label, undoable: undoable), basedOn: await session.current.snapshot.revision)
    }

    func command(_ files: [String: String?], label: String = "Edit", undoable: Bool = true, append: [String: String] = [:],
                 delay: UInt64 = 0, hangs: Bool = false) throws -> Data {
        try JSONEncoder().encode(TestRules.Command(label: label, files: files, undoable: undoable, append: append, delay: delay, hangs: hangs))
    }

    // MARK: - State

    /// The store's state folder of a book, by its id.
    func stateFolder(_ id: String = BookTestCase.id) throws -> URL {
        let url = BookClaim.url(id, locations)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func home(_ id: String = BookTestCase.id) throws -> BookHome? { try StateFolder(existing: BookClaim.url(id, locations)).flatMap(BookHome.read) }
    func pending(_ id: String = BookTestCase.id) throws -> PendingSave? { try StateFolder(existing: BookClaim.url(id, locations)).flatMap(PendingSave.find) }

    /// Electron's state folder of a book, made.
    func electronFolder(_ folder: URL) throws -> URL {
        let url = locations.electronState!.appendingPathComponent(try FolderIdentity.electronKey(of: folder.path))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// What a crash leaves: the book and its state as they are now, as another book in places of their own.
    func afterACrash(of folder: URL, id: String, number: Int) throws -> (URL, BookLocations) {
        let copy = work.appendingPathComponent("crash-\(number).imageflow", isDirectory: true)
        let books = local.appendingPathComponent("crash-\(number)")
        try FileManager.default.copyItem(at: folder, to: copy)
        try FileManager.default.copyItem(at: locations.books, to: books)
        let places = BookLocations(books: books)
        let state = try XCTUnwrap(try StateFolder(existing: BookClaim.url(id, places)))
        var home = try XCTUnwrap(try BookHome.read(state))
        (home.path, home.folder) = (copy.path, try FolderIdentity(copy.path))
        try home.write(state.path)
        return (copy, places)
    }

    // MARK: - Files

    /// False on exFAT, where every file may be read and written by everyone.
    func keepsPermissions() throws -> Bool {
        try write("x", work, "mode")
        chmod(work.path + "/mode", 0o400)
        return try BookFiles.info(work.path + "/mode").st_mode & 0o777 == 0o400
    }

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
