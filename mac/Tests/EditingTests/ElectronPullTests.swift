import XCTest
import Foundation
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowBookRules
import ImageFlowEditing

/// Pulls that Electron left unfinished: each state its own code leaves when it stops (Tests/SyncTests/Fixtures/make-electron-pulls.mjs), opened here, and compared with what
/// Electron makes of the same state when it opens the book.
final class ElectronPullTests: XCTestCase {
    /// What a folder holds, by path: the SHA-256 of a file, `-> target` for a link, `/` for an empty folder.
    typealias Picture = [String: String]
    struct Case: Decodable {
        struct Ending: Decodable { let book: Int, state: Int }
        let name: String, book: Int, state: Int, finished: Bool?, error: String?, after: Ending
    }
    struct Fixtures: Decodable {
        struct Content: Decodable { let text: String?, base64: Data? }
        let contents: [String: Content], folders: [Picture], cases: [Case]
        func bytes(_ digest: String) throws -> Data {
            let content = try XCTUnwrap(contents[digest], digest)
            if let bytes = content.base64 { return bytes }
            return Data(try XCTUnwrap(content.text).utf8)
        }
        func named(_ name: String) throws -> Case { try XCTUnwrap(cases.first { $0.name == name }, name) }
    }
    private static let fixtures = Result {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try JSONDecoder().decode(Fixtures.self, from: Data(contentsOf: tests.appendingPathComponent("SyncTests/Fixtures/electron-pulls.json")))
    }
    private var fixtures: Fixtures { get throws { try Self.fixtures.get() } }

    private var work = URL(fileURLWithPath: "/"), local = URL(fileURLWithPath: "/")
    /// The books are where `IMAGEFLOW_BOOK_TEST_FOLDER` says, as in BookTests.
    override func setUpWithError() throws {
        func folder(_ parent: URL) throws -> URL {
            let folder = parent.appendingPathComponent("imageflow-electron-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return URL(fileURLWithPath: try BookFiles.realPath(folder.path), isDirectory: true)
        }
        let given = ProcessInfo.processInfo.environment["IMAGEFLOW_BOOK_TEST_FOLDER"].map { URL(fileURLWithPath: $0) }
        (work, local) = (try folder(given ?? FileManager.default.temporaryDirectory), try folder(FileManager.default.temporaryDirectory))
    }
    override func tearDownWithError() throws { for folder in [work, local] { try FileManager.default.removeItem(at: folder) } }

    // MARK: - A Mac with a book

    struct Mac {
        let folder: URL, locations: BookLocations, electron: URL
        var own: StateFolder { get throws { try XCTUnwrap(try BookClaim.existing(folder.path, locations)?.0) } }
        var ownWork: [String] { get throws { (try? FileManager.default.contentsOfDirectory(atPath: locations.books.path).filter { $0.hasPrefix("electron-pull-") }) ?? [] } }
        func open(_ access: BookAccess = .edit, _ rules: (any BookRules)? = nil) async throws -> BookSession {
            var saving = BookSaving.onRequest
            saving.watches = false
            let rules = try rules ?? SwiftBookRules(template: EditGolden("everything").declarations)
            return try await BookSession.open(folder, locations: locations, rules: rules, access: access, saving: saving)
        }
    }

    private func paint(_ picture: Picture, _ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (path, value) in picture {
            let place = folder.path + "/" + path
            let parent = value == "/" ? place : (place as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
            if value.hasPrefix("-> ") { try FileManager.default.createSymbolicLink(atPath: place, withDestinationPath: String(value.dropFirst(3))) }
            else if value != "/" { try BookFiles.writeDurably(fixtures.bytes(value), to: place) }
        }
    }
    /// `leaves`: also what a stop leaves lying about.
    private func look(_ folder: URL) throws -> Picture {
        var found: Picture = [:]
        func walk(_ path: String) throws {
            let names = try BookFiles.entries(of: path.isEmpty ? folder.path : folder.path + "/" + path)
            if names.isEmpty && !path.isEmpty { found[path] = "/" }
            for name in names {
                let inner = path.isEmpty ? name : path + "/" + name, place = folder.path + "/" + inner, info = try BookFiles.info(place)
                if BookFiles.isDirectory(info) { try walk(inner) }
                else if info.st_mode & S_IFMT == S_IFLNK { found[inner] = "-> " + (try FileManager.default.destinationOfSymbolicLink(atPath: place)) }
                else { found[inner] = try BookContent.digest(of: place) }
            }
        }
        try walk("")
        return found
    }
    /// Without staging files, which each side sweeps where its own are, and without empty folders and what macOS adds on exFAT (`._…`), which are no part of a book.
    private func book(_ picture: Picture) -> Picture { picture.filter { $0.value != "/" && !($0.key as NSString).lastPathComponent.hasPrefix(".imageflow") && !($0.key as NSString).lastPathComponent.hasPrefix("._") } }

    /// The book first, as it was: what is newer than the record was written after the pull began.
    private func mac(_ one: Case) throws -> Mac {
        let base = local.appendingPathComponent(UUID().uuidString), folder = work.appendingPathComponent(UUID().uuidString + ".imageflow", isDirectory: true)
        try paint(fixtures.folders[one.book], folder)
        let state = base.appendingPathComponent("persistence")
        let electron = state.appendingPathComponent(try FolderIdentity.electronKey(of: folder.path), isDirectory: true)
        try paint(fixtures.folders[one.state], electron)
        let locations = BookLocations(books: base.appendingPathComponent("books"), electronState: state, electronApprovals: base.appendingPathComponent("access"), electronSources: base.appendingPathComponent("sources"))
        let mac = Mac(folder: folder, locations: locations, electron: electron)
        // But for what the case says that somebody wrote since.
        let since = one.name.contains("edited since") ? "texts/intro.md" : one.name.contains("came into the template") ? "template/mine.txt" : nil
        if since != nil, try isCoarse(folder) { Thread.sleep(forTimeInterval: 2.1) }
        try setRecordTime(mac, Date(timeIntervalSinceNow: since == nil ? 3 : 0))
        if let since { try writeAgain(since, mac) }
        return mac
    }

    /// Whether the volume knows only in which second or two a file was changed.
    private func isCoarse(_ folder: URL) throws -> Bool { try BookFiles.info(folder.path + "/project.json").st_ctimespec.tv_nsec % 10_000_000 == 0 }
    private func setRecordTime(_ mac: Mac, _ date: Date) throws {
        let record = mac.electron.path + "/sync/sync.json"
        if FileManager.default.fileExists(atPath: record) { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: record) }
    }
    private func writeAgain(_ path: String, _ mac: Mac) throws {
        let file = mac.folder.appendingPathComponent(path), bytes = try Data(contentsOf: file)
        try bytes.write(to: file)
    }

    private func object(_ bytes: Data?) throws -> NSDictionary { try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(bytes)) as? NSDictionary) }
    /// The record, but for when a pull was given up, the wording of why, and the state the book was in then.
    private func record(_ bytes: Data?) throws -> NSDictionary {
        let record = NSMutableDictionary(dictionary: try object(bytes))
        if let given = record["abandoned"] as? [String: Any], given["atOpen"] != nil {
            XCTAssertNotNil(given["at"])
            XCTAssertNotEqual(given["error"] as? String, "")
            record["abandoned"] = given.filter { !["at", "error", "bookStateRevision"].contains($0.key) }
        }
        return record
    }
    private func revision(_ mac: Mac) throws -> String {
        let project = try Data(contentsOf: mac.folder.appendingPathComponent("project.json")), photos = try Data(contentsOf: mac.folder.appendingPathComponent("photos.json"))
        let content = try BookContent.read(mac.folder.path, owned: SyncedSnapshot.ownedFiles(project))
        return try SyncedSnapshot.stateRevision(project: project, photos: photos, files: content.files, template: content.template)
    }

    /// That Electron's record and the book are as after Electron's own opening, and that nothing of the pull is left.
    private func compare(_ mac: Mac, _ one: Case, file: StaticString = #filePath, line: UInt = #line) throws {
        let after = try fixtures.folders[one.after.book], expected = book(after), here = book(try look(mac.folder))
        let states = try fixtures.folders[one.after.state]
        func theirs(_ name: String) throws -> Data? { try states[name].map(fixtures.bytes) }
        let wasGivenUp = try record(theirs("sync/sync.json"))["lastSynced"] == nil
        if wasGivenUp {
            // Electron writes until it fails; here it is known before. Each file is one of the two.
            let before = book(try fixtures.folders[one.book])
            for path in Set(expected.keys).union(before.keys).union(here.keys) {
                XCTAssertTrue(here[path] == expected[path] || here[path] == before[path], "\(one.name): \(path)", file: file, line: line)
            }
        } else {
            for path in Set(expected.keys).union(here.keys) where path != "assets-meta.json" { XCTAssertEqual(here[path], expected[path], "\(one.name): \(path)", file: file, line: line) }
            func facts(_ picture: Picture) throws -> NSDictionary? { try picture["assets-meta.json"].flatMap { digest in try? object(fixtures.bytes(digest)) } }
            XCTAssertEqual(try object(Data(contentsOf: mac.folder.appendingPathComponent("assets-meta.json"))), try facts(after), one.name, file: file, line: line)
        }
        for (place, state) in [("Electron's", try StateFolder(existing: mac.electron)!), ("the own", try mac.own)] {
            XCTAssertEqual(try record(state.bytes("sync/sync.json")), try record(theirs("sync/sync.json")), "\(one.name): \(place) record", file: file, line: line)
            // They name the record's bytes, which are written another way here.
            func marks(_ bytes: Data?, _ record: Data?) throws -> NSDictionary? {
                guard let bytes, let marks = try? object(bytes), let record, marks["record"] as? String == BookFiles.digest(record) else { return nil }
                return marks["lastSynced"] as? NSDictionary
            }
            XCTAssertEqual(try marks(state.bytes("sync/sync-marks.json"), state.bytes("sync/sync.json")), try marks(theirs("sync/sync-marks.json"), theirs("sync/sync.json")), one.name, file: file, line: line)
        }
        if wasGivenUp, let given = try object(mac.own.bytes("sync/sync.json"))["abandoned"] as? [String: Any], given["atOpen"] != nil, states["sync/sync.json"] != (try fixtures.folders[one.state]["sync/sync.json"]) {
            // By it the next sync knows that nothing was added to the mixture. It is of the book as it was left.
            XCTAssertEqual(given["bookStateRevision"] as? String, try? revision(mac), one.name, file: file, line: line)
        }
        XCTAssertNil(try PullSign.read(mac.folder.path), one.name, file: file, line: line)
        XCTAssertEqual(try mac.ownWork, [], one.name, file: file, line: line)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mac.electron.path + "/pending-save.json"), one.name, file: file, line: line)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try mac.own.path + "/sync/staged"), one.name, file: file, line: line)
    }

    private func kept(_ notices: [BookNotice]) throws -> [String: Data] {
        var kept: [String: Data] = [:]
        for case .kept(let path, let place) in notices {
            let link = try? FileManager.default.destinationOfSymbolicLink(atPath: place.path)
            kept[path] = try link.map { Data(("-> " + $0).utf8) } ?? Data(contentsOf: place)
        }
        return kept
    }

    // MARK: -

    /// The nightly run (`npm run test:mac:headless`) sets it, and opens each. Otherwise one of three: neighbours differ by one file.
    private static let isFullRun = ProcessInfo.processInfo.environment["IMAGEFLOW_FULL_TESTS"] == "1"

    /// The cases in four parts, so that they can run side by side.
    private func openAll(_ part: Int) async throws {
        for (index, one) in try fixtures.cases.enumerated() where index % 4 == part {
            if !Self.isFullRun && one.name.contains(": before") && index / 4 % 3 != 0 { continue }
            let mac = try mac(one), session = try await mac.open(), notices = session.openNotices
            try compare(mac, one)
            let isForeign = ["edited since", "came into the template", "original was replaced", "a link that goes"].contains { one.name.contains($0) }
            if !isForeign { XCTAssertEqual(try kept(notices), [:], one.name) }
            await session.close()
            // And that was all.
            let looked = try look(mac.folder), again = try await mac.open(), more = again.openNotices
            XCTAssertEqual(try kept(more), [:], one.name)
            XCTAssertEqual(try look(mac.folder), looked, one.name)
            await again.close()
        }
    }
    func testEachStopFirstPart() async throws { try await openAll(0) }
    func testEachStopSecondPart() async throws { try await openAll(1) }
    func testEachStopThirdPart() async throws { try await openAll(2) }
    func testEachStopLastPart() async throws { try await openAll(3) }

    // MARK: - What somebody else wrote since

    /// Electron writes over these. Here they are kept beside the book, and the user is told.
    func testWhatWasWrittenSinceIsKept() async throws {
        let mine = Data("mine\n".utf8)
        let expected: [(name: String, path: String, kept: Data)] = [("a text was edited since", "texts/intro.md", mine), ("a file came into the template", "template/mine.txt", mine),
                                                                    ("a template file is a link that goes", "template/shortcut", Data("-> parts".utf8))]
        for (name, path, bytes) in expected {
            for when in ["at the start", "half-way"] {
                let mac = try mac(fixtures.named(name + ", " + when))
                let session = try await mac.open()
                XCTAssertEqual(try kept(session.openNotices), [path: bytes], name)
                await session.close()
            }
        }
        // An original that is not the one the version replaces stays where it is, with both.
        let mac = try mac(fixtures.named("the original was replaced since, at the start")), session = try await mac.open()
        XCTAssertEqual(try kept(session.openNotices), [:])
        XCTAssertEqual(try Data(contentsOf: mac.folder.appendingPathComponent("photos/shore.jpg")), mine)
        await session.close()
    }

    // MARK: - Cut off here

    private struct Stopped: Error {}
    /// Fails at one step and at every one after it, as after a crash nothing is done any more.
    private final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var left: Int
        private(set) var step: SaveStep?
        init(after count: Int) { left = count }
        func pass(_ step: SaveStep) throws {
            try lock.withLock {
                if left == 0 { self.step = self.step ?? step; throw Stopped() }
                left -= 1
            }
        }
    }

    /// At each step of finishing it, the next opening ends where Electron would have ended from the start. Meanwhile the record says that the pull goes on, or that it has ended.
    private func cutOff(_ name: String) async throws {
        let one = try fixtures.named(name)
        for count in 0... {
            let mac = try mac(one), stop = Stop(after: count)
            var thrown: Error?
            do { _ = try PullRun.resume(mac.folder.path, mac.locations, reader: StagedSnapshots(), probe: stop.pass) } catch { thrown = error }
            guard let step = stop.step else { XCTAssertGreaterThan(count, 5, name); break }
            // The steps after the record do not throw: the pull has ended.
            let marked = try StateFolder(existing: mac.electron)!.sync()!.unfinished
            XCTAssertEqual(thrown != nil, marked, "\(name), \(step)")
            if marked {
                // Until Electron's own save is finished it is that which fails, as in any book.
                let isSaving = FileManager.default.fileExists(atPath: mac.electron.path + "/pending-save.json")
                if case BookError.syncStuck? = thrown {} else if !isSaving { XCTFail("\(name), \(step): \(String(describing: thrown))") }
                // Elsewhere, or by a store that cannot read what Electron staged, it is not opened for whole.
                do {
                    let session = try await mac.open(.edit, Unread(rules: SwiftBookRules(template: EditGolden("everything").declarations)))
                    await session.close()
                    XCTFail("\(name), \(step): opened without the version")
                } catch { XCTAssertEqual(error as? BookError, .unfinishedSync, "\(name), \(step)") }
            }
            let session = try await mac.open()
            try compare(mac, one)
            var kept = try kept(session.openNotices)
            // Where a volume cannot exchange two files, the old one of Electron's save is at hand for longer, and a crash leaves it beside the book.
            if try isCoarse(mac.folder) { for path in BookPath.manifests { kept[path] = nil } }
            XCTAssertEqual(kept, name.contains("edited") ? ["texts/intro.md": Data("mine\n".utf8)] : [:], "\(name), \(step)")
            await session.close()
        }
    }
    func testCutOffFromTheStart() async throws { try await cutOff("marked") }
    func testCutOffHalfWay() async throws { try await cutOff("a text was edited since, half-way") }
    func testCutOffInElectronsSave() async throws {
        let name = try XCTUnwrap(fixtures.cases.first { one in try! fixtures.folders[one.state]["pending-save.json"] != nil }).name
        try await cutOff(name)
    }

    /// Rules that cannot read what Electron staged.
    private struct Unread: BookRules {
        let rules: SwiftBookRules
        func validate(_ book: BookSnapshot) async throws { try await rules.validate(book) }
        func apply(_ commands: Data, to book: BookSnapshot, context: RulesContext) async throws -> BookChange { try await rules.apply(commands, to: book, context: context) }
        func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            try await rules.replay(step, direction, on: book, context: context)
        }
    }

    /// A run of this store moved files away, and then what was still to come is lost: the pull is given up, with every file in its place.
    func testGivingUpPutsBackWhatWasMoved() async throws {
        let one = try fixtures.named("marked"), mac = try mac(one)
        XCTAssertThrowsError(try PullRun.resume(mac.folder.path, mac.locations, reader: StagedSnapshots(), probe: { if $0 == .pullSigned { throw Stopped() } }))
        let work = try XCTUnwrap(StateFolder(existing: mac.locations.books.appendingPathComponent(mac.ownWork[0])))
        let plan = try XCTUnwrap(PullPlan.kept(in: work)), file = try XCTUnwrap(plan.resources.first { $0.path == "files/track.gpx" }), text = try XCTUnwrap(plan.documents.first { $0.path == "texts/intro.md" })
        // As a crash leaves it between the two renames; and with the new file there already, beside one that another program had written.
        let (place, aside) = (mac.folder.path + "/" + file.path, mac.folder.path + "/" + file.aside)
        try FileManager.default.moveItem(atPath: place, toPath: aside)
        try Data("mine\n".utf8).write(to: URL(fileURLWithPath: mac.folder.path + "/" + text.aside))
        try FileManager.default.removeItem(atPath: mac.electron.path + "/sync/staged/" + XCTUnwrap(file.after))
        let session = try await mac.open()
        XCTAssertEqual(try BookContent.digest(of: place), file.before)
        XCTAssertEqual(try kept(session.openNotices), ["texts/intro.md": Data("mine\n".utf8)])
        let record = try object(mac.own.bytes("sync/sync.json"))
        XCTAssertNil(record["pull"])
        XCTAssertNil(record["lastSynced"])
        XCTAssertNotNil(record["abandoned"])
        XCTAssertNil(try PullSign.read(mac.folder.path))
        await session.close()
    }

    /// Electron finds that out after it has written everything, and then gives the pull up.
    func testAVersionThatIsNotTheOneTheMarkerNames() async throws {
        let mac = try mac(fixtures.named("marked")), before = book(try look(mac.folder))
        let marker = try XCTUnwrap(JSONObject(XCTUnwrap(StateFolder(existing: mac.electron)?.bytes("sync/sync.json")))?.object("pull"))
        try replace(XCTUnwrap(marker.string("bookStateRevision")), String(repeating: "0", count: 64), mac)
        let session = try await mac.open(), record = try object(mac.own.bytes("sync/sync.json"))
        XCTAssertEqual(book(try look(mac.folder)), before)
        XCTAssertNil(record["pull"])
        XCTAssertNil(record["lastSynced"])
        XCTAssertNotNil(record["abandoned"])
        await session.close()
    }

    /// Electron's own save comes first: what is noted of the book that is given up is noted of the book as it then is.
    func testGivingUpAfterElectronsSave() async throws {
        let one = try XCTUnwrap(fixtures.cases.first { one in try fixtures.folders[one.state]["pending-save.json"] != nil }), mac = try mac(one)
        let marker = try XCTUnwrap(JSONObject(XCTUnwrap(StateFolder(existing: mac.electron)?.bytes("sync/sync.json")))?.object("pull"))
        try FileManager.default.removeItem(atPath: mac.electron.path + "/sync/staged/" + XCTUnwrap(marker.string("stateDigest")))
        let session = try await mac.open(), record = try object(mac.own.bytes("sync/sync.json"))
        XCTAssertNil(record["lastSynced"])
        // The save had the version's manifests, and everything else was in place.
        let (now, noted) = (try revision(mac), (record["abandoned"] as? [String: Any])?["bookStateRevision"] as? String)
        XCTAssertEqual(now, marker.string("bookStateRevision"))
        XCTAssertEqual(noted, now)
        await session.close()
    }

    /// Marks belong to the record whose digest they name. After another write of the record, as by 1.0 from before there were any, they count for nothing.
    func testMarksOfAnotherRecord() async throws {
        let mac = try mac(fixtures.named("marked"))
        try replace("\"enabled\":true", "\"enabled\":false", mac)
        let session = try await mac.open(), record = try object(mac.own.bytes("sync/sync.json"))
        XCTAssertNotNil(record["lastSynced"])
        XCTAssertEqual(record["enabled"] as? Bool, false)
        XCTAssertNil(try mac.own.bytes("sync/sync-marks.json"))
        await session.close()
    }

    /// The user goes back to 1.0 after a crash here, which finishes the pull itself. The sign is left over, and also when it comes back.
    func testElectronFinishesWhatWasBegunHere() async throws {
        let one = try fixtures.named("marked"), mac = try mac(one)
        XCTAssertThrowsError(try PullRun.resume(mac.folder.path, mac.locations, reader: StagedSnapshots(), probe: { if case .pullPlaced = $0 { throw Stopped() } }))
        let sign = mac.folder.path + "/" + PullSign.name, bytes = try Data(contentsOf: URL(fileURLWithPath: sign))
        let after = try fixtures.folders[one.after.book]
        for path in book(try look(mac.folder)).keys where after[path] == nil { try FileManager.default.removeItem(atPath: mac.folder.path + "/" + path) }
        for (path, value) in after where value != "/" { try? FileManager.default.removeItem(atPath: mac.folder.path + "/" + path); try paint([path: value], mac.folder) }
        try FileManager.default.removeItem(at: mac.electron)
        try paint(fixtures.folders[one.after.state], mac.electron)
        let session = try await mac.open()
        try compare(mac, one)
        await session.close()
        // With an edit since, the files say nothing: the state knows that this pull has ended.
        try Data("Edited\n".utf8).write(to: mac.folder.appendingPathComponent("texts/intro.md"))
        try bytes.write(to: URL(fileURLWithPath: sign))
        let again = try await mac.open()
        XCTAssertNil(try PullSign.read(mac.folder.path))
        await again.close()
    }

    /// Half finished here, and copied to another Mac: it says that it is no version, also with every file that the run began with.
    func testAMixtureIsKnownOnAnotherMac() async throws {
        let one = try fixtures.named("marked"), mac = try mac(one)
        XCTAssertThrowsError(try PullRun.resume(mac.folder.path, mac.locations, reader: StagedSnapshots(), probe: { if $0 == .pullSigned { throw Stopped() } }))
        let other = Mac(folder: mac.folder, locations: BookLocations(books: local.appendingPathComponent("other")), electron: mac.electron)
        do {
            let session = try await other.open()
            await session.close()
            XCTFail("opened")
        } catch { XCTAssertEqual(error as? BookError, .unfinishedSync) }
    }

    // MARK: - What is refused, where Electron gives up or goes on

    private func refused(_ mac: Mac, _ what: String, _ access: BookAccess = .edit, file: StaticString = #filePath, line: UInt = #line) async throws -> BookError? {
        let (book, state) = (book(try look(mac.folder)), try BookFiles.read(mac.electron.path + "/sync/sync.json", maximum: 1 << 20))
        do {
            let session = try await mac.open(access)
            await session.close()
            XCTFail(what + ": opened", file: file, line: line)
            return nil
        } catch {
            XCTAssertEqual(self.book(try look(mac.folder)), book, what, file: file, line: line)
            XCTAssertEqual(try BookFiles.read(mac.electron.path + "/sync/sync.json", maximum: 1 << 20), state, what, file: file, line: line)
            return error as? BookError
        }
    }

    func testALockedFileIsNamed() async throws {
        let one = try fixtures.named("marked"), mac = try mac(one), path = mac.folder.path + "/template/parts/changed.txt"
        XCTAssertEqual(chflags(path, UInt32(UF_IMMUTABLE)), 0)
        defer { chflags(path, 0) }
        let error = try await refused(mac, "a locked file")
        XCTAssertEqual(error, .syncStuck(.notWritable("template/parts/changed.txt")))
        XCTAssertEqual(chflags(path, 0), 0)
        let session = try await mac.open()
        try compare(mac, one)
        await session.close()
    }

    /// Electron gives the pull up, and does not open the book either. The version is not lost for a file that somebody can repair.
    func testDamagedManifestsHere() async throws {
        let one = try fixtures.named("marked"), mac = try mac(one), photos = mac.folder.appendingPathComponent("photos.json"), good = try Data(contentsOf: photos)
        try Data("{ \"shore\": ".utf8).write(to: photos)
        let error = try await refused(mac, "damaged photos.json")
        guard case .syncStuck? = error else { return XCTFail("\(String(describing: error))") }
        try good.write(to: photos)
        let session = try await mac.open()
        try compare(mac, one)
        await session.close()
    }

    /// What a newer version of the app staged or recorded is for that version. Electron gives such a pull up.
    func testANewerVersion() async throws {
        let one = try fixtures.named("marked")
        let newer = try mac(one), state = try XCTUnwrap(StateFolder(existing: newer.electron)), marker = try XCTUnwrap(JSONObject(XCTUnwrap(state.bytes("sync/sync.json")))?.object("pull"))
        let digest = try XCTUnwrap(marker.string("stateDigest")), blob = newer.electron.path + "/sync/staged/" + digest
        let bytes = Data(String(decoding: try BookFiles.read(blob, maximum: 1 << 20), as: UTF8.self).replacingOccurrences(of: "{\"assetsMeta\"", with: "{\"aNewMember\":1,\"assetsMeta\"").utf8)
        try BookFiles.writeDurably(bytes, to: (blob as NSString).deletingLastPathComponent + "/" + BookFiles.digest(bytes))
        try replace(digest, BookFiles.digest(bytes), newer)
        let refusal = try await refused(newer, "a newer snapshot")
        XCTAssertTrue(refusal.map { "\($0)".contains("Update ImageFlow") } ?? false, "\(String(describing: refusal))")
        let extended = try mac(one)
        try replace("\"targetCommit\"", "\"aNewMember\":1,\"targetCommit\"", extended, first: "\"pull\":{")
        let other = try await refused(extended, "a newer marker")
        XCTAssertTrue(other.map { "\($0)".contains("Update ImageFlow") } ?? false, "\(String(describing: other))")
    }
    private func replace(_ old: String, _ new: String, _ mac: Mac, first: String = "") throws {
        let record = mac.electron.appendingPathComponent("sync/sync.json"), text = try String(contentsOf: record, encoding: .utf8)
        XCTAssertTrue(text.contains(first + old))
        try Data(text.replacingOccurrences(of: first + old, with: first + new).utf8).write(to: record)
    }

    func testReadOnlyAndWhileElectronHasItOpen() async throws {
        let mac = try mac(fixtures.named("marked"))
        let readOnly = try await refused(mac, "read-only", .readOnly)
        XCTAssertEqual(readOnly, .unfinishedSync)
        XCTAssertEqual(try mac.ownWork, [])
        // As releases before the socket wrote it, whose owner is known by its process: this one.
        let lock = mac.electron.appendingPathComponent("writer.lock")
        try Data("{\"version\":1,\"pid\":\(getpid()),\"token\":\"\(UUID().uuidString.lowercased())\"}".utf8).write(to: lock)
        let open = try await refused(mac, "open in Electron")
        XCTAssertEqual(open, .alreadyOpen)
    }

    // MARK: - A book that was taken over before

    /// It was open in this app, then again in 1.0, which was cut off in a pull. The record here is the one of then.
    func testATakenBook() async throws {
        let first = try fixtures.named("staged, and not marked")
        for (name, isGivenUp) in [("marked", false), ("a staged file is missing, at the start", true)] {
            let one = try fixtures.named(name), mac = try mac(first)
            let session = try await mac.open()
            await session.close()
            let own = try XCTUnwrap(mac.own.bytes("sync/sync.json"))
            try FileManager.default.removeItem(at: mac.electron)
            try paint(fixtures.folders[one.state], mac.electron)
            for count in 0... {
                let stop = Stop(after: count)
                _ = try? PullRun.resume(mac.folder.path, mac.locations, reader: StagedSnapshots(), probe: stop.pass)
                if try StateFolder(existing: mac.electron)!.sync()?.unfinished == false { break }
                // While the marker is there, nothing here takes the book for the version of a remote unless it is.
                if try isGivenUp && mac.own.bytes("sync/sync.json") != own { XCTAssertNil(try object(mac.own.bytes("sync/sync.json"))["lastSynced"]) }
            }
            let again = try await mac.open(), now = try record(mac.own.bytes("sync/sync.json"))
            if isGivenUp {
                // With what it had last synced, the mixture would count as edits of that version.
                XCTAssertNil(now["lastSynced"])
                XCTAssertNotNil(now["abandoned"])
            } else {
                // An older base than Electron's: what was pulled then counts as changed on both sides alike.
                XCTAssertEqual(now, try record(own))
                XCTAssertEqual(try revision(mac), try JSONObject(XCTUnwrap(StateFolder(existing: mac.electron)!.bytes("sync/sync.json")))?.object("lastSynced")?.string("bookStateRevision"))
            }
            XCTAssertNil(now["pull"])
            await again.close()
        }
    }
}
