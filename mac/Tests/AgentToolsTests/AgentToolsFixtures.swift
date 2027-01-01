import XCTest
import Foundation
@testable import ImageFlowAgentTools
import ImageFlowAgents
@testable import ImageFlowBook
import ImageFlowBookCore
@testable import ImageFlowBookRules
import ImageFlowConcurrency
import ImageFlowEditing
import ImageFlowTemplateCompiler
@testable import ImageFlowPictures

/// What `work` returns. A test that is right has it soon; one that is wrong fails here instead of hanging.
func soon<Value: Sendable>(_ what: String, _ file: StaticString = #filePath, _ line: UInt = #line, _ work: @escaping @Sendable () async -> Value) async throws -> Value {
    do { return try await FirstAnswer<Value>.answer(within: .seconds(30)) { await work() } } catch {
        XCTFail("\(what) did not end", file: file, line: line)
        throw error
    }
}

/// Fixtures/calls.json or sources.json, which the generator wrote.
struct AgentCalls {
    let project: Data, photos: Data, declarations: DefaultFormatDeclarations
    let steps: [JObject], fingerprints: [JObject]
    /// What the page says of the template, as JSON.
    let template: String

    init(_ name: String = "calls") throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).json")
        let all = try XCTUnwrap(JSONParser.parse(Data(contentsOf: file)).object)
        project = Data(try XCTUnwrap(all.string("project")).utf8)
        photos = Data(try XCTUnwrap(all.string("photos")).utf8)
        let template = try XCTUnwrap(all.object("template"))
        self.template = String(decoding: JSONText.compact(.record(Record(template))), as: UTF8.self)
        declarations = try DefaultFormatDeclarations(Template(json: JSONText.compact(.record(Record(template)))), defaultFormatID: XCTUnwrap(template.string("formatId")))
        steps = all.array("steps")?.items.compactMap(\.object) ?? []
        fingerprints = all.array("fingerprints")?.items.compactMap(\.object) ?? []
    }
}

/// A window that answers what a test tells it to.
final class TestWindow: AgentWindow, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [WindowState] = [], asked = 0, meanwhile: (@Sendable (Int) async -> Void)?
    var fault: TemplateFault?
    /// One for each question, and the last for all others.
    func say(_ states: WindowState..., meanwhile: (@Sendable (Int) async -> Void)? = nil) { lock.withLock { (answers, asked, self.meanwhile) = (states, 0, meanwhile) } }
    var questions: Int { lock.withLock { asked } }

    func state() async -> WindowState {
        let (number, meanwhile) = lock.withLock { () -> (Int, (@Sendable (Int) async -> Void)?) in
            asked += 1
            return (asked, self.meanwhile)
        }
        await meanwhile?(number)
        return lock.withLock { answers.isEmpty ? .free : answers[min(number, answers.count) - 1] }
    }
    func originals(of book: BookSnapshot) async -> RulesContext { RulesContext() }
    /// Without an answer of its own it is the fault, or what `Open` says that the template declares.
    var declared: AgentTemplate = .unavailable("No template"), photos: [String: AgentPicture] = [:], whileReading: (@Sendable () async -> Void)?
    func template() async -> AgentTemplate {
        await lock.withLock { whileReading }?()
        return lock.withLock { fault.map(AgentTemplate.fault) ?? declared }
    }
    func pictures() async -> [String: AgentPicture] { lock.withLock { photos } }
    /// What the template would be with the files of a draft, and what of those the window was asked for.
    var drafted: (@Sendable ([String: Data]) -> AgentTemplate)?, draftedFiles: [[String: Data]] = []
    static let draftedBundle = URL(fileURLWithPath: "/drafted.js")
    func template(with files: [String: Data]) async -> (template: AgentTemplate, bundle: URL?) {
        lock.withLock { draftedFiles.append(files) }
        return (drafted?(files) ?? .unavailable("No template"), Self.draftedBundle)
    }
    var typed: [[String: Data]] = []
    func types(with files: [String: Data]) async -> AgentTypes {
        lock.withLock { typed.append(files) }
        return AgentTypes([], total: 0, files: [])
    }
    var sdkState: AuthoringSDK.State?
    func sdk() async -> AuthoringSDK.State? { lock.withLock { sdkState } }
    var packages: @Sendable () async throws -> PackageBuild = { throw TemplatePackagesFailure.unavailable("No npm") }
    func rebuildPackages() async throws -> PackageBuild { try await lock.withLock { packages }() }
    /// Without it there are no pages to draw a book on.
    var page: TestPage?
    func looks() async -> Int? { lock.withLock { page?.looks } }
    /// The templates the books were drawn with.
    var templates: [URL?] = []
    func drawing(of book: BookSnapshot, fixture: Data?, template: URL?) async throws -> any DrawnBook {
        lock.withLock { templates.append(template) }
        guard let page = lock.withLock({ page }) else { throw CheckDrawingFailure("No pages") }
        return page.book(book, fixture)
    }
    /// Where the previews of imported photos go.
    var previews: PicturePreviewStore?
    func looking(at files: [String], as kind: FileSource.Kind, accept: [String], in book: BookSnapshot) async -> FileImport? {
        guard let previews else { return nil }
        return await FileImport.looking(at: files, as: kind, links: false, isExplicit: false, accept: accept, sources: FileSource.all(project: book.project, photos: book.photos), in: book.folder.path, previews)
    }
}

/// Declarations that cannot be had.
struct NoTemplate: TemplateDeclarationsSource {
    func defaultFormatDeclarations(for book: BookSnapshot) async throws -> DefaultFormatDeclarations { throw TemplateDeclarationFault(message: "Unexpected \"}\"") }
}

class AgentToolsTestCase: XCTestCase {
    private(set) var work = URL(fileURLWithPath: "/")
    private var sessions: [BookSession] = []

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-agent-tools-" + UUID().uuidString, isDirectory: true).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }
    override func tearDown() async throws {
        for session in sessions { try? await FirstAnswer<Void>.answer(within: .seconds(5)) { await session.abandon() } }
        try FileManager.default.removeItem(at: work)
    }

    struct Open {
        let folder: URL, session: BookSession, queue: EditQueue, window: TestWindow, agent: AgentBook, handle: String
        var book: BookSnapshot { get async { await session.current.snapshot } }
        var revision: String { get async { await agent.revision(of: book) } }

        /// A request on the book as it is.
        func request(_ key: String, _ operations: String, dryRun: Bool = false) async throws -> ApplyBookChangesArguments {
            let list = try XCTUnwrap(JSONParser.parse(Data(operations.utf8)).array).items.map { AgentValue(Value($0)) }
            return ApplyBookChangesArguments(project: handle, expectedRevision: await revision, idempotencyKey: key, label: "Agent’s " + key, operations: list, dryRun: dryRun)
        }
        func apply(_ request: ApplyBookChangesArguments, _ file: StaticString = #filePath, _ line: UInt = #line) async throws -> Result<ApplyBookChangesResult, Error> {
            try await soon("the call", file, line) { do { return .success(try await agent.apply(request, by: AgentToolsTestCase.caller)) } catch { return .failure(error) } }
        }
        /// A tool that only `AgentBook` knows, with what it threw.
        func call<Answer: Sendable>(_ file: StaticString = #filePath, _ line: UInt = #line, _ work: @escaping @Sendable (AgentBook) async throws -> Answer) async throws -> Result<Answer, Error> {
            try await soon("the call", file, line) { [agent] in do { return .success(try await work(agent)) } catch { return .failure(error) } }
        }
        func file(_ name: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(name)) }
    }
    static let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL
    /// The reference as `build.sh` puts it into the app.
    static let reference = AgentReference(skills: sources.appendingPathComponent("skills"), agents: sources.appendingPathComponent("mac/Sources/Agents/Resources"))
    static let caller = AgentCaller(name: "Fixture", session: "fixture-session")

    func makeBook(_ calls: AgentCalls) throws -> URL {
        let folder = work.appendingPathComponent("Book.imageflow", isDirectory: true)
        let book = try XCTUnwrap(LegacyConversion.files(project: Array(calls.project), photos: Array(calls.photos)))
        var files = ["project.json": Data(book.project), "photos.json": Data(book.photos), "template/index.tsx": Data("export default {};\n".utf8)]
        let sources = try JSONParser.parse(calls.project).object
        for (_, text) in sources?.object("texts")?.entries ?? [] { if let path = text.string ?? text.object?.string("path") { files[path] = Data("A text.\n".utf8) } }
        for (_, text) in sources?.object("files")?.entries ?? [] { if let path = text.string { files[path] = Data("A file.\n".utf8) } }
        for (path, bytes) in files {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: file)
        }
        return folder
    }
    var locations: BookLocations { BookLocations(books: work.appendingPathComponent("state", isDirectory: true)) }
    func ledger(_ open: Open) async throws -> URL {
        let id = await open.book.bookID
        return BookClaim.url(try XCTUnwrap(id), locations).appendingPathComponent("history/ledger.jsonl")
    }

    /// Nothing is saved but what is asked for.
    func open(_ folder: URL, _ template: any TemplateDeclarationsSource, access: BookAccess = .edit, reference: AgentReference = reference, patience: Duration = .seconds(30), rulesPatience: TimeInterval = 20) async throws -> Open {
        let rules = SwiftBookRules(template: template, patience: rulesPatience)
        let session = try await BookSession.open(folder, locations: locations, rules: rules, outsideChanges: .reportedByHost, access: access, saving: .onRequest)
        sessions.append(session)
        let queue = EditQueue(session, rules: rules), window = TestWindow(), handle = UUID().uuidString.lowercased()
        window.previews = try PicturePreviewStore(folder: work.appendingPathComponent("previews", isDirectory: true))
        if let template = template as? Declared { window.declared = .declared(template.declarations) }
        return Open(folder: folder, session: session, queue: queue, window: window, agent: AgentBook(handle, session, queue, window, reference, patience: patience), handle: handle)
    }
    func open(reference: AgentReference = reference, patience: Duration = .seconds(30)) async throws -> Open {
        let calls = try AgentCalls()
        return try await open(try makeBook(calls), Declared(calls.declarations), reference: reference, patience: patience)
    }
    struct Declared: TemplateDeclarationsSource {
        let declarations: DefaultFormatDeclarations
        init(_ declarations: DefaultFormatDeclarations) { self.declarations = declarations }
        func defaultFormatDeclarations(for book: BookSnapshot) async throws -> DefaultFormatDeclarations { declarations }
    }
}

extension Result where Failure == Error {
    var answer: Success? { try? get() }
    var refusal: AgentFailure? { if case .failure(let error) = self { return error as? AgentFailure }; return nil }
    var isCancelled: Bool { if case .failure(is CancellationError) = self { return true }; return false }
}
