import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync

/// The core's rules, with edits that say what files are to hold: `{"texts": {"texts/a.md": "…"}, "project": {"title": "…"}, "photos": {"segla.caption": "…"}}`.
private struct EngineRules: BookRules {
    let rules: SwiftBookRules
    /// Done once, before the next book is found valid: the last thing before a version goes into a book.
    let once: Locked<(@Sendable () throws -> Void)?>
    /// Whether a book of formats 1 to 7 is converted before an edit, as this app does. Without it the Mac edits such a book as it is, as ImageFlow 1.1 does.
    var converts = true
    var stagedStates: (any StagedStateReader)? { rules.stagedStates }
    func validate(_ book: BookSnapshot) async throws {
        let body = once.change { body in defer { body = nil }; return body }
        try body?()
        try await rules.validate(book)
    }
    func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange {
        try await rules.replay(step, direction, on: book, context: context)
    }
    func conversion(of book: BookSnapshot) async throws -> BookConversion? { converts ? try await rules.conversion(of: book) : nil }
    func apply(_ edit: BookEdit, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
        guard case .text(_, let command) = edit.change else { return try await rules.apply(edit, to: book, context: context) }
        let edit = try Value(parsing: command.text).record ?? Record()
        var edits: [String: FileEdit] = [:]
        for (path, text) in edit["texts"]?.record?.fields ?? [] { edits[path] = .write(Data((text.string ?? "").utf8)) }
        for (name, bytes) in [("project", book.project), ("photos", book.photos)] {
            guard let changes = edit[name]?.record else { continue }
            var content = try Value(parsing: bytes).record ?? Record()
            for (key, value) in changes.fields { content = content.setting(key.split(separator: ".").map { ExactString(String($0)) }, value) }
            edits[name + ".json"] = .write(Data(JSONText.file(content)))
        }
        return BookChange(edits: edits, label: "Test")
    }
}

/// What an app would know of the pictures on one Mac.
actor TestPictures: SyncPictures {
    var known = SyncPicturesHere(), previews: [String: SyncPreview] = [:]
    /// Done whenever the engine is about to read the book.
    var onLook: (@Sendable () -> Void)?
    func here() -> SyncPicturesHere {
        onLook?()
        return known
    }
    func onLook(_ body: (@Sendable () -> Void)?) { onLook = body }
    func preview(of digest: String) -> SyncPreview? { previews[digest] }
    func keep(_ preview: SyncPreview, of digest: String) { previews[digest] = preview }
    func withoutPreview(_ digests: Set<String>) -> Set<String> { digests.filter { previews[$0] == nil } }
    /// The linked texts and files whose original this Mac can read. It has looked for all.
    var readable: Set<String> = []
    func unreadable(_ linked: [String: String]) -> Set<String> { Set(linked.keys).subtracting(readable) }
    func set(_ id: String, _ file: SyncPicturesHere.File, preview: Data? = nil) {
        known.files[id] = file
        if let preview { previews[file.digest] = SyncPreview(bytes: preview, type: .jpeg) }
    }
}

/// A clock that a test sets forward.
final class TestClock: Sendable {
    private let time = Locked(Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { time.value }
    func wait(_ seconds: TimeInterval) { time.change { $0 += seconds } }
}

/// One Mac with a copy of the book, its own state of it and its own connection to the remote.
final class Mac: @unchecked Sendable {
    let name: String, folder: URL, locations: BookLocations, store: WatchedStore, pictures = TestPictures(), clock: TestClock
    private(set) var session: BookSession!, engine: SyncEngine!, remote: SyncRemote!
    let rules: any BookRules
    /// What each opening of the book finds of the remote; nil for nothing.
    var cache: (@Sendable () -> any RemoteCache)?

    init(_ name: String, _ folder: URL, _ local: URL, _ store: any SyncStore, _ clock: TestClock, _ rules: any BookRules) {
        (self.name, self.folder, locations, self.store) = (name, folder, BookLocations(books: local), WatchedStore(store))
        (self.clock, self.rules) = (clock, rules)
    }
    /// Opens the book; after a session before, which is let go of as a crash does it, with nothing of what it and the engine had in memory.
    func open() async throws {
        await session?.abandon()
        store.step = { _, _ in }
        (session, engine, remote) = try await opened()
    }
    /// A session of its own of the book, and what syncs it.
    func opened() async throws -> (BookSession, SyncEngine, SyncRemote) {
        let session = try await BookSession.open(folder, locations: locations, rules: rules, outsideChanges: .reportedByHost, saving: .onRequest)
        // A copied folder: the user says that it is the same book.
        if await session.question != nil { try await session.answer(.same) }
        let remote = SyncRemote(store, cache: cache?() ?? MemoryRemoteCache()), clock = clock
        var options = SyncEngine.Options(mac: name)
        options.now = { clock.now }
        return (session, SyncEngine(session, remote, pictures: pictures, options: options), remote)
    }

    func edit(_ json: String) async throws { _ = try await session.apply(BookEdit(.text("test", contents: ExactString(json))), basedOn: session.current.snapshot.revision) }
    func title(_ title: String) async throws { try await edit(#"{"project": {"title": "\#(title)"}}"#) }
    func caption(_ photo: String, _ caption: String) async throws { try await edit(#"{"photos": {"\#(photo).caption": "\#(caption)"}}"#) }
    /// Photos of a library, say, of which this Mac has previews alone: these bytes nothing makes smaller.
    func addPictures(_ count: Int, of size: Int, named name: String = "many") async throws {
        try await session.save()
        var photos = try json("photos.json") as? [String: Any] ?? [:], facts: [String: Data] = [:]
        for number in 0..<count {
            var bytes = Data(count: size)
            bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, size) }
            let id = "\(name)-\(number)", digest = SyncDigest.of(Data(UUID().uuidString.utf8))
            photos[id] = ["path": "photos/\(id).jpg", "caption": ""]
            facts[id] = Data(#"{"width": 10, "height": 8, "digest": "\#(digest)", "verified": "2026-12-01T10:00:00.000Z"}"#.utf8)
            await pictures.keep(SyncPreview(bytes: bytes, type: .jpeg), of: digest)
        }
        try await edit(String(decoding: JSONSerialization.data(withJSONObject: ["photos": photos]), as: UTF8.self))
        await session.record(pictureFacts: facts)
    }
    func write(_ path: String, _ text: String) async throws { try await edit(#"{"texts": {"\#(path)": "\#(text.replacingOccurrences(of: "\n", with: "\\n"))"}}"#) }

    func text(_ path: String) throws -> String { try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8) }
    func json(_ path: String, in folder: URL? = nil) throws -> NSDictionary { try object(Data(contentsOf: (folder ?? self.folder).appendingPathComponent(path))) }
    func title(in folder: URL? = nil) throws -> String? { try json("project.json", in: folder)["title"] as? String }
    /// The IDs of the spreads.
    func spreads() throws -> [String] { try XCTUnwrap(json("project.json")["spreads"] as? [NSDictionary]).compactMap { $0["id"] as? String } }
    func removeLastSpread() async throws {
        try await session.save()
        let left = try XCTUnwrap(json("project.json")["spreads"] as? [NSDictionary]).dropLast()
        try await edit(String(decoding: JSONSerialization.data(withJSONObject: ["project": ["spreads": Array(left)]]), as: UTF8.self))
        try await session.save()
    }
    func changeSpread(_ number: Int, _ change: (NSMutableDictionary) -> Void) async throws {
        try await session.save()
        let spreads = try XCTUnwrap(json("project.json")["spreads"] as? [NSDictionary]).map { NSMutableDictionary(dictionary: $0) }
        change(spreads[number])
        try await edit(String(decoding: JSONSerialization.data(withJSONObject: ["project": ["spreads": spreads]]), as: UTF8.self))
        try await session.save()
    }
    /// The photos that the first spread has set aside.
    func setAside() throws -> [String] {
        let displaced = try XCTUnwrap(json("project.json")["spreads"] as? [NSDictionary])[0]["displaced"] as? [NSDictionary] ?? []
        return displaced.compactMap { ($0["state"] as? NSDictionary)?["photo"] as? String }
    }
    func caption(_ photo: String) throws -> String? { (try json("photos.json")[photo] as? NSDictionary)?["caption"] as? String }
    var record: SyncRecord { get async throws { try await session.syncRecord() } }

    /// Of `sync.json`, as a test wants it.
    func set(record: [String: Any]) async throws {
        let bytes = try JSONSerialization.data(withJSONObject: record)
        try await session.withState { try PullPlan.replaceDurably($0, PullPlan.recordName, with: bytes) }
    }
}
func object(_ bytes: Data) throws -> NSDictionary { try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? NSDictionary) }

struct Cut: Error {}

/// The nightly run (`npm run test:mac:headless`) sets it: the tests then leave nothing out (mac/README.md).
let isFullRun = ProcessInfo.processInfo.environment["IMAGEFLOW_FULL_TESTS"] == "1"

/// Several Macs over one store, with copies of a book of the edit goldens (Tests/BookCoreTests/Fixtures/edits).
class EngineTestCase: XCTestCase {
    private(set) var work: URL!
    var store: any SyncStore = MemoryStore() { didSet { storage = nil } }
    /// What `store` is a connection to, unless a test has put another in its place.
    private(set) var storage: TestStorage?
    func newStorage() -> TestStorage { .inMemory() }
    private(set) var clock = TestClock()
    private var macs: [Mac] = []
    let beforeTaking = Locked<(@Sendable () throws -> Void)?>(nil)
    private var golden: (project: String, photos: String, rules: EngineRules)!
    static let bookID = "11111111-2222-4333-8444-555555555555"

    override func setUp() async throws { try await begin() }
    override func tearDown() async throws { try await end() }
    /// A new store and no Macs, also in the middle of a test.
    func begin() async throws {
        try await end()
        let storage = newStorage()
        (work, store, clock) = (try scratch(), storage.connect(), TestClock())
        self.storage = storage
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../BookCoreTests/Fixtures/edits/everything/book.json").standardizedFileURL
        let book = try XCTUnwrap(Value(parsing: Data(contentsOf: file)).record), template = try XCTUnwrap(book["template"]?.record)
        let declarations = try DefaultFormatDeclarations(Template(json: JSONText.compact(.record(template))), defaultFormatID: XCTUnwrap(template.string("formatId")))
        // Two spreads are enough, and are read many times in each test.
        var project = try XCTUnwrap(Record(parsing: XCTUnwrap(book.string("savedProject"))))
        let spreads = try XCTUnwrap(project["spreads"]?.list)
        // As the app writes it, the lowest that has what is left.
        project["schemaVersion"] = .number(3)
        project["spreads"] = .list(Array(spreads.prefix(2)))
        golden = (String(decoding: JSONText.file(project), as: UTF8.self), try XCTUnwrap(book.string("savedPhotos")), EngineRules(rules: SwiftBookRules(template: declarations), once: beforeTaking))
    }
    private func end() async throws {
        for mac in macs { await mac.session?.abandon() }
        macs = []
    }

    /// The format of the book that the Macs begin with. The Macs of a book of ImageFlow 1.1 edit it as that does, and do not convert it, unless a test says so.
    var isLegacy: Bool { true }
    func mac(_ name: String, _ folder: URL, converts: Bool? = nil) async throws -> Mac {
        var rules = golden.rules
        rules.converts = converts ?? !isLegacy
        let mac = Mac(name, folder, work.appendingPathComponent(name + "/state"), storage?.connect() ?? store, clock, rules)
        try await mac.open()
        macs.append(mac)
        return mac
    }
    /// The first Mac, with the book as it was made. `changing`: what else its manifests have.
    func first(_ name: String = "Studio", converts: Bool? = nil, changing: ((_ project: inout Record, _ photos: inout Record) -> Void)? = nil) async throws -> Mac {
        let folder = work.appendingPathComponent(name + "/Coast.imageflow", isDirectory: true)
        var project = try XCTUnwrap(Value(parsing: golden.project).record), photos = try XCTUnwrap(Value(parsing: golden.photos).record)
        changing?(&project, &photos)
        var manifests = (project: JSONText.file(project), photos: JSONText.file(photos))
        if !isLegacy, let new = try LegacyConversion.files(project: manifests.project, photos: manifests.photos) { manifests = (new.project, new.photos) }
        var files = ["project.json": String(decoding: manifests.project, as: UTF8.self), "photos.json": String(decoding: manifests.photos, as: UTF8.self), "template/index.tsx": "export default {};\n", "template/Style.css": "p { color: red; }\n"]
        for path in ["texts/arrival.md", "texts/notebook.md", "texts/return.md", "files/kvaenan.gpx", "files/table.csv"] { files[path] = "One.\n\nTwo.\n\nThree.\n" }
        for (path, text) in files {
            let place = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: place)
        }
        return try await mac(name, folder, converts: converts)
    }
    /// Another Mac to which the folder was copied, and which begins to sync.
    func second(_ name: String, of mac: Mac, converts: Bool? = nil) async throws -> Mac {
        try await mac.session.save()
        let folder = work.appendingPathComponent(name + "/Coast.imageflow", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: mac.folder, to: folder)
        let other = try await self.mac(name, folder, converts: converts)
        try await inSync(other.engine.start())
        return other
    }
    /// Two that have the same book.
    func pair(converts: Bool? = nil, changing: ((_ project: inout Record, _ photos: inout Record) -> Void)? = nil) async throws -> (Mac, Mac) {
        let one = try await first(converts: converts, changing: changing)
        try await inSync(one.engine.start())
        let other = try await second("Laptop", of: one, converts: converts)
        // Commits of one moment have no order that a test could name.
        clock.wait(60)
        return (one, other)
    }

    /// A photo whose original this Mac has, with its fact in the book.
    func add(_ id: String, _ text: String, to mac: Mac, preview: Bool = true) async throws -> String {
        let place = work.appendingPathComponent(mac.name + "/" + UUID().uuidString), bytes = Data(text.utf8), digest = SyncDigest.of(bytes)
        try bytes.write(to: place)
        await mac.pictures.set(id, .init(digest: digest, url: place), preview: preview ? Data(("preview of " + text).utf8) : nil)
        let fact = #"{"width": 10, "height": 8, "digest": "\#(digest)", "verified": "2026-12-01T10:00:00.000Z"}"#
        await mac.session.record(pictureFacts: [id: Data(fact.utf8)])
        return digest
    }
    /// Two versions on the remote, neither of which follows the other: `other` sends its edit in the moment before `one` does.
    func fork(_ one: Mac, _ other: Mac) async throws {
        try await at(one, .before, "/snapshots/") { [clock] in
            let sent = try await other.engine.sync()
            XCTAssertEqual(sent.pushed.count, 1)
            clock.wait(1)
        }
        try await one.engine.sync()
        one.store.step = { _, _ in }
        clock.wait(1)
        let count = try await tips().count
        XCTAssertEqual(count, 2)
    }
    /// `one` does something, and `other` does something else in the moment before `one` sends what it made: as if they had no network while they decided.
    func together(_ one: Mac, _ first: () async throws -> SyncOutcome, _ other: @escaping @Sendable () async throws -> SyncOutcome) async throws -> (SyncOutcome, SyncOutcome) {
        let theirs = Locked<SyncOutcome?>(nil)
        try await at(one, .before, "/snapshots/") {
            let outcome = try await other()
            theirs.change { $0 = outcome }
        }
        let mine = try await first()
        one.store.step = { _, _ in }
        return (mine, try XCTUnwrap(theirs.value))
    }
    /// Does something once, as a Mac puts something.
    func at(_ mac: Mac, _ moment: WatchedStore.Moment, _ request: String, _ body: @escaping @Sendable () async throws -> Void) async throws {
        let isDone = Locked(false)
        mac.store.step = { now, asked in
            guard now == moment, asked.hasPrefix("put"), asked.contains(request), !isDone.value else { return }
            isDone.change { $0 = true }
            try await body()
        }
    }

    @discardableResult
    func inSync(_ outcome: SyncOutcome, line: UInt = #line) throws -> SyncOutcome { try Self.inSync(outcome, line: line) }
    @discardableResult static func inSync(_ outcome: SyncOutcome, line: UInt = #line) throws -> SyncOutcome {
        guard case .inSync = outcome.result else { throw XCTestError(.failureWhileWaiting, userInfo: [NSLocalizedDescriptionKey: "line \(line): \(outcome.result)"]) }
        return outcome
    }
    func diverged(_ outcome: SyncOutcome, line: UInt = #line) throws -> SyncDivergence {
        guard case .diverged(let divergence) = outcome.result else { throw XCTestError(.failureWhileWaiting, userInfo: [NSLocalizedDescriptionKey: "line \(line): \(outcome.result)"]) }
        return divergence
    }
    /// Read by nobody's cache.
    func commits(_ bookID: String = bookID) async throws -> [CommitHeader] { try await SyncRemote(store).commits(bookID).sorted { $0.createdAt < $1.createdAt } }
    func tips(_ bookID: String = bookID) async throws -> [CommitHeader] { try await SyncRemote(store).tips(bookID) }

    /// That these Macs have one book, and the remote has it as its only latest version.
    func assertSame(_ macs: Mac..., line: UInt = #line) async throws {
        let tips = try await tips()
        XCTAssertEqual(tips.count, 1, line: line)
        for mac in macs {
            let synced = try await XCTUnwrapped(mac.record.lastSynced)
            XCTAssertEqual(synced.commitId, tips.last?.commitID, mac.name, line: line)
            // Each Mac keeps the order of the members in its files.
            for path in ["project.json", "photos.json"] { XCTAssertEqual(try mac.json(path), try macs[0].json(path), mac.name, line: line) }
            let book = try await LocalBook(mac.session.savedBook(ownedFiles: LocalBook.ownedFiles), id: Self.bookID, pictures: SyncPicturesHere())
            // By the rule of the version that the commit has.
            for revision in [tips.last?.bookStateRevision, synced.bookStateRevision] { XCTAssertTrue(book.isNamed(by: revision ?? ""), mac.name, line: line) }
        }
    }
    func XCTUnwrapped<Value>(_ value: Value?, line: UInt = #line) throws -> Value { try XCTUnwrap(value, line: line) }
    /// The books beside this one that a conflict made.
    func copies(_ mac: Mac) throws -> [URL] {
        let place = mac.folder.deletingLastPathComponent()
        return try FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.contains("(Conflict") }
    }
    /// Stops a Mac as it puts something: from then on nothing it asks for is done (`before`), or that one is and nobody hears of it (`after`).
    func cut(_ mac: Mac, _ moment: WatchedStore.Moment, _ request: String) -> Locked<Bool> {
        let isCut = Locked(false)
        mac.store.step = { now, asked in
            if isCut.value || (now == moment && asked.hasPrefix("put") && asked.contains(request)) {
                isCut.change { $0 = true }
                throw SyncStoreError(.unavailable)
            }
        }
        return isCut
    }
    func assertFails(_ mac: Mac, line: UInt = #line, _ check: (any Error) -> Bool = { _ in true }) async {
        do {
            let outcome = try await mac.engine.sync()
            XCTFail("no error: \(outcome.result)", line: line)
        } catch { XCTAssertTrue(check(error), "\(error)", line: line) }
    }
}
