import CryptoKit
import ImageFlowBookCore
import XCTest
@testable import ImageFlowBook
@testable import ImageFlowLegacyImport

/// The nightly run (`npm run test:mac:headless`) sets it: the tests then leave nothing out (mac/README.md).
let isFullRun = ProcessInfo.processInfo.environment["IMAGEFLOW_FULL_TESTS"] == "1"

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
    /// A call that never answers was made.
    var hanging: @Sendable () -> Void = {}

    static func hang() async { await withCheckedContinuation { unanswered.value.append($0) } }
    /// Kept, since a continuation that is dropped is reported as a mistake.
    private static let unanswered = Box<[CheckedContinuation<Void, Never>]>([])

    func validate(_ book: BookSnapshot) async throws {
        if silent() { await Self.hang() }
        if String(decoding: book.project, as: UTF8.self).contains("\"rules-refuse\"") { throw Refused() }
    }

    func conversion(of book: BookSnapshot) async throws -> BookConversion? { nil }
    func apply(_ edit: BookEdit, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
        XCTAssertFalse(Thread.isMainThread)
        let command = try JSONDecoder().decode(Command.self, from: edit.command)
        if command.hangs { hanging(); await Self.hang() }
        try await Task.sleep(nanoseconds: command.delay)
        var edits = command.files.mapValues { text in text.map { FileEdit.write(Data($0.utf8)) } ?? .remove }
        for (path, text) in command.append { edits[path] = .write(book.documents[path]! + Data(text.utf8)) }
        return BookChange(edits: edits, label: command.label, undoable: command.undoable, report: EditReport(messages: context.originals.keys.map(\.text)))
    }

    /// What a non-undoable change did to photos.json stays; everything else goes where the step says.
    func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange {
        replayed(direction)
        return BookChange(edits: (direction == .undo ? step.undo : step.redo).filter { $0.key != "photos.json" }, label: step.label)
    }
}

/// What only the rules of a test understand, in the place of a text's contents.
extension BookEdit {
    init(command: Data) { self.init(.text("command", contents: ExactString(String(decoding: command, as: UTF8.self)))) }
    var command: Data { if case .text(_, let contents) = change { Data(contents.text.utf8) } else { Data() } }
}
extension BookSession {
    func apply(_ command: Data, basedOn revision: BookRevision, context: RulesContext = RulesContext(), terms: EditTerms = EditTerms()) async throws -> BookCommit {
        try await apply(BookEdit(command: command), basedOn: revision, context: context, terms: terms)
    }
}

let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

class BookTestCase: XCTestCase {
    /// The sessions `open` made. One that a test left open, by design or because it failed, is ended after it.
    private let sessions = Box<[BookSession]>([])
    /// What each of them has said since it was opened: `event` takes from there.
    private let said = Box<[ObjectIdentifier: AsyncStream<BookEvent>]>([:])
    /// Where the books are: `IMAGEFLOW_BOOK_TEST_FOLDER`, to run the tests on another kind of volume, or a temporary folder.
    var work: URL!
    private var local: URL!
    var locations: BookLocations {
        LegacyImport.locations(books: local.appendingPathComponent("books"), userData: local)
    }

    override func setUpWithError() throws {
        let given = ProcessInfo.processInfo.environment["IMAGEFLOW_BOOK_TEST_FOLDER"].map { URL(fileURLWithPath: $0) }
        (work, local) = (try folder(in: given ?? FileManager.default.temporaryDirectory), try folder(in: FileManager.default.temporaryDirectory))
    }

    private func folder(in parent: URL) throws -> URL {
        let folder = try TestFolder.of(parent).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return URL(fileURLWithPath: try BookFiles.realPath(folder.path), isDirectory: true)
    }

    override func tearDown() async throws {
        for session in sessions.value { try? await RulesCall<Void>.answer(within: 5) { await session.abandon() } }
        (sessions.value, said.value) = ([], [:])
        // What refuses to go is `TestFolder`'s.
        for folder in [work, local] { if let folder { try? FileManager.default.removeItem(at: folder) } }
    }

    // MARK: - Books

    /// The `bookId` of the book made last.
    static var id: String { get { lastID.value } set { lastID.value = newValue } }
    private static let lastID = Box("")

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

    func open(_ folder: URL, access: BookAccess = .edit, rules: any BookRules = TestRules(), patience: TimeInterval = 30,
              saving: BookSaving = .onRequest, outsideChanges: OutsideChanges = .watched) async throws -> BookSession {
        let session = try await BookSession.open(folder, locations: locations, rules: rules, outsideChanges: outsideChanges, access: access, rulesPatience: patience, saving: saving)
        sessions.value.append(session)
        said.value[ObjectIdentifier(session)] = session.events
        return session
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

    func id(_ folder: URL) throws -> String? { BookFormat.id(of: try Data(contentsOf: folder.appendingPathComponent("project.json"))) }

    struct Visit { let id: String, notices: [BookNotice], question: BookQuestion? }

    /// Opens and closes a book.
    @discardableResult
    func visit(_ folder: URL, answer: BookAnswer? = nil) async throws -> Visit {
        let session = try await open(folder)
        let question = await session.question
        if let answer { try await session.answer(answer) }
        let id = await session.bookID
        await session.close()
        return Visit(id: try XCTUnwrap(id), notices: session.openNotices, question: question)
    }

    /// Edits and saves a book, which gives it its id.
    func change(_ folder: URL, _ text: String) async throws {
        let session = try await open(folder)
        try await edit(session, ["texts/intro.md": text])
        try await session.save()
        await session.close()
    }

    func copy(_ folder: URL, _ name: String) throws -> URL {
        let copy = work.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: folder, to: copy)
        return copy
    }

    /// A mark in a state folder, to see where the state goes.
    func mark(_ id: String, _ text: String) throws { try write(text, try stateFolder(id), "mark") }
    func mark(_ id: String) -> String? { text(BookClaim.url(id, locations), "mark") }

    /// The folders of state.
    func names() throws -> [String] { try BookFiles.names(in: locations.books.path).filter { !["claims.lock", "taken-over", "writers", "legacy-import"].contains($0) }.sorted() }

    /// False on exFAT and FAT, which cannot say where a folder is by its number.
    func findsFolders() throws -> Bool {
        var info = statfs()
        guard statfs(work.path, &info) == 0 else { throw BookFiles.failure("Reading", work.path) }
        let type = withUnsafePointer(to: &info.f_fstypename) { $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) } }
        return !["exfat", "msdos"].contains(type)
    }

    /// Makes the home of a state folder one on a disk that is not connected.
    func disconnect(_ id: String, volume: String? = "00000000-1111-2222-3333-444444444444") throws {
        var home = try XCTUnwrap(try home(id))
        home.folder = FolderIdentity(volume: volume, inode: home.folder.inode, birth: home.folder.birth)
        try home.write(try stateFolder(id).path)
    }

    /// Electron's state folder of a book, made.
    func electronFolder(_ folder: URL) throws -> URL {
        let url = locations.electronState!.appendingPathComponent(try FolderIdentity.electronKey(of: folder.path))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The lock of a book folder across both apps, as desktop/shared-lock.ts names it.
    func lockFile(_ folder: URL, _ places: BookLocations? = nil) throws -> String {
        let info = try BookFiles.info(folder.path, following: true)
        return (places ?? locations).books.path + "/writers/\(info.st_ino)-\(nanoseconds(info.st_birthtimespec)).lock"
    }

    /// Whether the lock can be had right now, as the bridge asks: 75 is `lockf`'s answer for one that is taken.
    func isFree(_ file: String) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
        process.arguments = ["-k", "-s", "-t", "0", file, "/usr/bin/true"]
        try process.run()
        process.waitUntilExit()
        XCTAssertTrue([0, 75].contains(process.terminationStatus), "lockf answered \(process.terminationStatus)")
        return process.terminationStatus == 0
    }

    /// A place for state besides that of the test: always on the startup disk.
    func states(_ name: String) -> URL { local.appendingPathComponent(name) }

    /// What a crash leaves: the book and its state as they are now, as another book in places of their own.
    var afterACrash: AfterACrash { AfterACrash(work: work, local: local, locations: locations) }
    /// By itself, so that a probe can take it to the thread a save runs on.
    struct AfterACrash {
        let work: URL, local: URL, locations: BookLocations
        func callAsFunction(of folder: URL, id: String, number: Int) throws -> (URL, BookLocations) {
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
    }

    // MARK: - Files

    /// False on exFAT, where every file may be read and written by everyone.
    func keepsPermissions() throws -> Bool {
        try write("x", work, "mode")
        chmod(work.path + "/mode", 0o400)
        return try BookFiles.info(work.path + "/mode").st_mode & 0o777 == 0o400
    }

    func text(_ folder: URL, _ path: String) -> String? { Self.text(folder, path) }
    static func text(_ folder: URL, _ path: String) -> String? {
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

    func error<T>(_ body: () async throws -> T) async -> BookError? { await Self.error(body) }
    static func error<T>(_ body: () async throws -> T) async -> BookError? {
        do { _ = try await body(); return nil } catch { return error as? BookError }
    }

    /// What a session made by `open` says from its opening on, for one reader.
    func events(_ session: BookSession) -> AsyncStream<BookEvent> { said.value[ObjectIdentifier(session)]! }

    /// Lets others run until something is so.
    func until(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () async throws -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(60)
        while try await !condition() {
            if ContinuousClock.now > end { return try XCTUnwrap(nil as Void?, "never: \(what)", file: file, line: line) }
            await Task.yield()
        }
    }

    /// The first event that `matching` accepts, of those since the last one it returned. The limit only ends a test that has failed.
    func event<T: Sendable>(_ session: BookSession, within seconds: Double = 60, file: StaticString = #filePath, line: UInt = #line,
                  _ matching: @escaping @Sendable (BookEvent) -> T?) async throws -> T {
        let events = self.events(session)
        let found = await withTaskGroup(of: T?.self) { group in
            group.addTask { for await event in events { if let value = matching(event) { return value } }; return nil }
            group.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); return nil }
            defer { group.cancelAll() }
            return await group.next()!
        }
        return try XCTUnwrap(found, "no such event", file: file, line: line)
    }
}

/// The Electron bridge with a book open, as far as this app can tell: `/usr/bin/lockf` on the book's lock file, running `cat` on a pipe that closes when the app is gone
/// (desktop/shared-lock.ts).
final class Bridge: @unchecked Sendable {
    let process = Process()
    private let life = Pipe(), said = Pipe(), ended = DispatchSemaphore(value: 0)
    /// Whether it has the lock: false when somebody else had it.
    let holds: Bool

    init(_ file: String) throws {
        try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
        process.arguments = ["-k", "-s", "-t", "0", file, "/bin/sh", "-c", "echo held; exec /bin/cat >/dev/null"]
        (process.standardInput, process.standardOutput, process.standardError) = (life, said, FileHandle.nullDevice)
        // Not `waitUntilExit`, which waits for ever on another thread than the one that started it.
        process.terminationHandler = { [ended] _ in ended.signal() }
        try process.run()
        try said.fileHandleForWriting.close()
        // Its word, or the end of its output when it was refused.
        holds = !said.fileHandleForReading.availableData.isEmpty
        if !holds { wait() }
    }

    private func wait() {
        ended.wait()
        ended.signal()
    }

    /// The book is closed there, or the app is gone, however it went: its end of the pipe closes.
    func end() {
        try? life.fileHandleForWriting.close()
        wait()
    }
}

/// One folder for everything the tests of this process make in a place. A small process beside them waits for their end, however they
/// end, disconnects the disk images in it and removes it.
enum TestFolder {
    private static let made = Box<[String: URL]>([:])
    private static let lives = Box<[FileHandle]>([])

    static func of(_ parent: URL) throws -> URL {
        if let there = made.value[parent.path] { return there }
        let folder = parent.appendingPathComponent("imageflow-book-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let process = Process(), life = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Reads until this process is gone and the pipe with it.
        process.arguments = ["-c", """
            trap '' HUP INT TERM
            read -r _
            for disk in "$0"/*/mount; do
                [ -d "$disk" ] || continue
                hdiutil detach -force -quiet "$disk" & job=$!
                (sleep 20; kill -9 $job) & limit=$!
                wait $job; kill $limit
            done
            chmod -R u+rwX "$0"
            rm -rf "$0"
            """, folder.path]
        process.standardInput = life
        (process.standardOutput, process.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
        try process.run()
        lives.value.append(life.fileHandleForWriting)
        made.value[parent.path] = folder
        return folder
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

struct Injected: LocalizedError { var errorDescription: String? { "Injected." } }
