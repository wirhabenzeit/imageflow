import XCTest
import Foundation
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowBookRules
import ImageFlowEditing

/// What `work` returns. A test that is right has it soon; one that is wrong fails here instead of hanging.
func soon<Value: Sendable>(_ what: String, _ file: StaticString = #filePath, _ line: UInt = #line, _ work: @escaping @Sendable () async -> Value) async throws -> Value {
    do { return try await RulesCall<Value>.answer(within: 30) { await work() } } catch {
        XCTFail("\(what) did not end", file: file, line: line)
        throw error
    }
}

/// Books of the edit goldens (Tests/BookCoreTests/Fixtures/edits) as folders, open behind an edit queue.
class EditingTestCase: XCTestCase {
    private(set) var work = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-editing-" + UUID().uuidString, isDirectory: true).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }
    /// One that a failed test left open is ended after it.
    override func tearDown() async throws {
        for session in sessions { try? await RulesCall<Void>.answer(within: 5) { await session.abandon() } }
        sessions = []
        try FileManager.default.removeItem(at: work)
    }
    private var sessions: [BookSession] = []

    struct Open {
        let folder: URL, session: BookSession, queue: EditQueue, rules: SwiftBookRules
        var revision: BookRevision { get async { await session.current.snapshot.revision } }

        func ask(_ operations: EditOperation..., label: String? = nil) async -> EditOutcome { await ask(.operations(operations), label: label) }
        func ask(_ edit: EditRequest.Edit, label: String? = nil, context: RulesContext = RulesContext()) async -> EditOutcome {
            let request = EditRequest(basedOn: await revision, edit: edit, label: label, context: context)
            return (try? await soon("the edit") { await queue.request(request) }) ?? .unchanged(BookRevision(id: "none"), BookHistoryState(undo: nil, redo: nil), messages: [])
        }
        func file(_ name: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(name)) }
    }

    /// Nothing is saved until the test asks. `wrap` puts other rules around those of the core.
    func open(_ golden: EditGolden, random: RandomBytes = .system, maximumAnswers: Int = 100, wrap: (SwiftBookRules) -> any BookRules = { $0 }) async throws -> Open {
        let folder = work.appendingPathComponent(UUID().uuidString + ".imageflow", isDirectory: true)
        var files = ["project.json": golden.project, "photos.json": golden.photos, "template/index.tsx": Data("export default {};\n".utf8)]
        for path in try golden.texts { files[path] = Data("A text.\n".utf8) }
        for (path, bytes) in files {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: file)
        }
        let rules = SwiftBookRules(template: golden.declarations, random: random)
        return try await open(folder, rules, maximumAnswers: maximumAnswers, wrap: wrap)
    }
    /// Each book has a place of its own for the state on this Mac: opened beside another one, a copy of a book gets a new id.
    func open(_ folder: URL, _ rules: SwiftBookRules, maximumAnswers: Int = 100, wrap: (SwiftBookRules) -> any BookRules = { $0 }) async throws -> Open {
        var saving = BookSaving.onRequest
        saving.watches = false
        let locations = BookLocations(books: work.appendingPathComponent("state-of-" + folder.lastPathComponent, isDirectory: true))
        let session = try await BookSession.open(folder, locations: locations, rules: wrap(rules), saving: saving)
        sessions.append(session)
        return Open(folder: folder, session: session, queue: EditQueue(session, rules: rules, maximumAnswers: maximumAnswers), rules: rules)
    }
}

extension FollowerBooks {
    func book(_ file: StaticString = #filePath, _ line: UInt = #line) async throws -> FollowerBook {
        let book = try await soon("the wait for a book", file, line) { await self.next() }
        return try XCTUnwrap(book, "the listener was sent away", file: file, line: line)
    }
}

extension EditOutcome {
    var edit: AppliedEdit? { if case .applied(let edit) = self { return edit }; return nil }
    var refusal: EditRefusal? { if case .refused(let refusal) = self { return refusal }; return nil }
    var isUnchanged: Bool { if case .unchanged = self { return true }; return false }
}

/// A book of the goldens and its cases; `Goldens.swift` of BookCoreTests says more about their form.
struct EditGolden {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BookCoreTests/Fixtures/edits")
    let folder: URL, declarations: DefaultFormatDeclarations
    var name: String { folder.lastPathComponent }
    /// As the app writes the files.
    let project: Data, photos: Data
    /// As the TypeScript app wrote them: what the cases are changes of.
    let legacy: (project: Data, photos: Data)
    /// The id the TypeScript rules gave a book without one.
    let newID: String

    static func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: fixtures.path).filter { !$0.hasPrefix(".") }.sorted() }

    init(_ name: String) throws { try self.init(Self.fixtures.appendingPathComponent(name)) }
    init(_ folder: URL) throws {
        self.folder = folder
        let book = try XCTUnwrap(Self.read(folder, "book"))
        func file(_ saved: String, _ read: String) throws -> Data { Data(try XCTUnwrap(book.string(saved) ?? book.string(read)).utf8) }
        legacy = (try file("savedProject", "project"), try file("savedPhotos", "photos"))
        (project, photos) = (try Self.converted(project: legacy.project), try Self.converted(photos: legacy.photos))
        newID = try XCTUnwrap(book.string("bookID"))
        let template = try XCTUnwrap(book.object("template"))
// Not as a page reports it: the goldens' template declares a list with a default it does not accept itself, which no page may.
        declarations = try DefaultFormatDeclarations(Template(json: JSONText.compact(.record(Record(template)))), defaultFormatID: XCTUnwrap(template.string("formatId")))
    }
    private static func read(_ folder: URL, _ file: String) throws -> JObject? {
        let url = folder.appendingPathComponent(file + ".json")
        return FileManager.default.fileExists(atPath: url.path) ? try JSONParser.parse(Data(contentsOf: url)).object : nil
    }
    /// What the TypeScript rules wrote, as it is after the conversion.
    static func converted(project: Data) throws -> Data { Data(JSONText.file(LegacyConversion.converted(project: try XCTUnwrap(JSONParser.parse(project).object), photos: JObject()).project)) }
    static func converted(photos: Data) throws -> Data { Data(JSONText.file(LegacyConversion.converted(project: JObject(), photos: try XCTUnwrap(JSONParser.parse(photos).object)).photos)) }
    /// The steps of each case of a command; empty for a book without cases of it.
    func cases(_ command: String) throws -> [(name: String, steps: [JObject])] {
        (try Self.read(folder, command)?.array("cases")?.items ?? []).compactMap(\.object).map { ($0.string("name") ?? "", $0.array("steps")?.items.compactMap(\.object) ?? []) }
    }
    var texts: [String] {
        get throws {
            (try JSONParser.parse(project).object?.object("texts")?.entries ?? []).compactMap { $1.string ?? $1.object?.string("path") }
        }
    }
    /// A file as changes of a base, by lines (`LineBase`).
    static func applying(_ delta: JSON?, to base: Data) throws -> Data {
        guard let items = delta?.array?.items else { return base }
        let lines = base.split(separator: 0x0A, omittingEmptySubsequences: false)
        var out: [Data] = []
        for item in items {
            if let line = item.string { out.append(Data(line.utf8)); continue }
            let range = try XCTUnwrap(item.array).items.compactMap(\.number).map { Int($0) }
            out += lines[range[0]..<range[0] + range[1]]
        }
        return Data(out.joined(separator: [0x0A]))
    }
}

/// The core's rules, which a test can stop before an edit, and with commands the core has none for: they come as an operation `test`.
struct TestRules: BookRules {
    let rules: SwiftBookRules
    /// Each call of `apply` says here that it has begun, and then waits until the test lets it go.
    var gate: Gate?

    func validate(_ book: BookSnapshot) async throws { try await rules.validate(book) }
    func conversion(of book: BookSnapshot) async throws -> BookConversion? { nil }
    func apply(_ commands: Data, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
        let request = try JSONParser.parse(commands).object
        if let gate { await gate.pass(request?.string("label") ?? "") }
        guard let test = request?.array("operations")?.items.first?.object, test.string("op") == "test" else {
            return try await rules.apply(commands, to: book, context: context)
        }
        if test.has("fail") { throw Broken() }
        var edits: [String: FileEdit] = [:]
        if let text = test.object("text") { edits[text.string("path") ?? ""] = .write(Data((text.string("content") ?? "").utf8)) }
        for (file, bytes) in [("project", book.project), ("photos", book.photos)] {
            guard let changes = test.object(file) else { continue }
            let content = Record(try XCTUnwrap(JSONParser.parse(bytes).object))
            let new = changes.entries.reduce(content) { record, change in
                let path = change.key.split(separator: ".").map { ExactString(String($0)) }
                if case .null = change.value { return record.removing(path) }
                return record.setting(path, Value(change.value))
            }
            edits[file + ".json"] = .write(Data(JSONText.file(new)))
        }
        return BookChange(edits: edits, label: "Test")
    }
    func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange {
        try await rules.replay(step, direction, on: book, context: context)
    }
    struct Broken: Error {}
}

/// Holds each edit until the test lets it go. Whatever waits here for ever, because the test or the queue is wrong, fails after a while and goes on.
actor Gate {
    private var begun: [String] = [], held: [RulesCall<Void>] = [], waiting: [RulesCall<Void>] = []

    func pass(_ name: String) async {
        begun.append(name)
        for waiter in waiting { waiter.end(.success(())) }
        waiting = []
        let call = RulesCall<Void>()
        held.append(call)
        await wait(call, "nobody let \(name) go")
    }
    /// The edits that have begun, once there are `count`.
    func begun(_ count: Int) async -> [String] {
        while begun.count < count || held.isEmpty {
            let call = RulesCall<Void>()
            waiting.append(call)
            guard await wait(call, "\(begun.count) edits began, not \(count)") else { break }
        }
        return begun
    }
    func letGo() {
        guard !held.isEmpty else { return XCTFail("no edit waits") }
        held.removeFirst().end(.success(()))
    }
    @discardableResult
    private func wait(_ call: RulesCall<Void>, _ what: @autoclosure () -> String) async -> Bool {
        let limit = DispatchWorkItem { call.end(.failure(BookError.rulesSilent)) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: limit)
        defer { limit.cancel() }
        do { try await call.answer(); return true } catch BookError.rulesSilent { XCTFail(what()); return false } catch { return false }
    }
}
