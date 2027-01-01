import XCTest
import Foundation
@testable import ImageFlowBook
@testable import ImageFlowBookCore
import ImageFlowEditing
@testable import ImageFlowLegacyImport

/// Pulls that Electron left unfinished: each state its own code leaves when it stops (Fixtures/electron-pulls.json, written by make-electron-pulls.mjs of a9efa416 with the code of desktop/), opened here, and compared with what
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
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        return try JSONDecoder().decode(Fixtures.self, from: Data(contentsOf: tests.appendingPathComponent("Fixtures/electron-pulls.json")))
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
        /// The lock of the folder that both apps take, which a session holds before it does anything.
        func lock() throws -> FolderLock { try FolderLock(FolderIdentity(folder.path), locations) }
        var ownWork: [String] { get throws { (try? FileManager.default.contentsOfDirectory(atPath: locations.books.path).filter { $0.hasPrefix("electron-pull-") }) ?? [] } }
        func open(_ access: BookAccess = .edit, _ rules: (any BookRules)? = nil, here: Bool = false) async throws -> BookSession {
            let rules = try rules ?? SwiftBookRules(template: EditGolden("everything").declarations)
            return try await BookSession.open(folder, locations: locations, rules: rules, outsideChanges: .reportedByHost, access: access, finishingSyncHere: here, saving: .onRequest)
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
        let locations = LegacyImport.locations(books: base.appendingPathComponent("books"), userData: base)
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
            func facts(_ picture: Picture) throws -> NSDictionary? { picture["assets-meta.json"].flatMap { digest in try? object(fixtures.bytes(digest)) } }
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
        // Every third step, or all of them in the nightly run.
        for count in stride(from: 0, to: Int.max, by: Self.isFullRun ? 1 : 3) {
            let mac = try mac(one), stop = Stop(after: count)
            var thrown: Error?
            do { _ = try PullRun.resume(mac.folder.path, mac.locations, holding: mac.lock(), reader: StagedSnapshots(), probe: stop.pass) } catch { thrown = error }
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
        func conversion(of book: BookSnapshot) async throws -> BookConversion? { try await rules.conversion(of: book) }
        func apply(_ edit: BookEdit, to book: BookSnapshot, context: RulesContext) async throws -> BookChange { try await rules.apply(edit, to: book, context: context) }
        func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            try await rules.replay(step, direction, on: book, context: context)
        }
    }

    /// A run of this store moved files away, and then what was still to come is lost: the pull is given up, with every file in its place.
    func testGivingUpPutsBackWhatWasMoved() async throws {
        let one = try fixtures.named("marked"), mac = try mac(one)
        XCTAssertThrowsError(try PullRun.resume(mac.folder.path, mac.locations, holding: mac.lock(), reader: StagedSnapshots(), probe: { if $0 == .pullSigned { throw Stopped() } }))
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
        XCTAssertThrowsError(try PullRun.resume(mac.folder.path, mac.locations, holding: mac.lock(), reader: StagedSnapshots(), probe: { if case .pullPlaced = $0 { throw Stopped() } }))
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
        XCTAssertThrowsError(try PullRun.resume(mac.folder.path, mac.locations, holding: mac.lock(), reader: StagedSnapshots(), probe: { if $0 == .pullSigned { throw Stopped() } }))
        let other = Mac(folder: mac.folder, locations: BookLocations(books: local.appendingPathComponent("other")), electron: mac.electron)
        do {
            let session = try await other.open()
            await session.close()
            XCTFail("opened")
        } catch { XCTAssertEqual(error as? BookError, .unfinishedSync) }
    }

    // MARK: - What is refused, where Electron gives up or goes on

    private func refused(_ mac: Mac, _ what: String, _ access: BookAccess = .edit, here: Bool = false, file: StaticString = #filePath, line: UInt = #line) async throws -> BookError? {
        let (book, state) = (book(try look(mac.folder)), try BookFiles.read(mac.electron.path + "/sync/sync.json", maximum: 1 << 20))
        do {
            let session = try await mac.open(access, here: here)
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

    func testReadOnly() async throws {
        let mac = try mac(fixtures.named("marked"))
        let readOnly = try await refused(mac, "read-only", .readOnly)
        XCTAssertEqual(readOnly, .unfinishedSync)
        XCTAssertEqual(try mac.ownWork, [])
    }

    /// Another process has the lock of the folder that both apps take, as the bridge does while it has the book open: `lockf`, as in desktop/shared-lock.ts. The pull
    /// may be its own, so nothing is done of it; once the lock is free it is finished.
    func testWhileTheBridgeHasTheBookOpen() async throws {
        for name in ["marked", "a text was edited since, half-way"] {
            let one = try fixtures.named(name), mac = try mac(one), info = try BookFiles.info(mac.folder.path)
            let writers = mac.locations.books.appendingPathComponent("writers"), bridge = Process(), life = Pipe(), said = Pipe()
            try FileManager.default.createDirectory(at: writers, withIntermediateDirectories: true)
            bridge.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
            bridge.arguments = ["-k", "-s", "-t", "0", writers.path + "/\(info.st_ino)-\(nanoseconds(info.st_birthtimespec)).lock", "/bin/sh", "-c", "echo held; exec /bin/cat >/dev/null"]
            (bridge.standardInput, bridge.standardOutput) = (life, said)
            let ended = DispatchSemaphore(value: 0)
            bridge.terminationHandler = { _ in ended.signal() }
            try bridge.run()
            try said.fileHandleForWriting.close()
            XCTAssertFalse(said.fileHandleForReading.availableData.isEmpty, "the other process has the lock")

            let folder = try look(mac.folder), record = try look(mac.electron)
            let refusal = try await refused(mac, "open in the bridge")
            XCTAssertEqual(refusal, .alreadyOpen, name)
            XCTAssertEqual(try look(mac.folder), folder, name)
            XCTAssertEqual(try look(mac.electron), record, name)
            XCTAssertEqual(try mac.ownWork, [], name)

            try life.fileHandleForWriting.close()
            XCTAssertEqual(ended.wait(timeout: .now() + 30), .success)
            let session = try await mac.open()
            try compare(mac, one)
            await session.close()
        }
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
                _ = try? PullRun.resume(mac.folder.path, mac.locations, holding: mac.lock(), reader: StagedSnapshots(), probe: stop.pass)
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

    /// As `testATakenBook`: open here, then in 1.0, which was cut off in a pull.
    private func markAgain(_ mac: Mac) throws {
        try FileManager.default.removeItem(at: mac.electron)
        try paint(fixtures.folders[fixtures.named("marked").state], mac.electron)
        try setRecordTime(mac, Date(timeIntervalSinceNow: 3))
    }

    /// The store's state of the book knows of a file beside the book that is the only one of its kind. Finishing Electron's pull does not sweep it.
    func testWhatTheOwnStateIsInDoubtOf() async throws {
        let mac = try mac(fixtures.named("staged, and not marked")), session = try await mac.open(), only = Data("the only copy\n".utf8)
        await session.close()
        let slot = BookPath.staging()
        try only.write(to: mac.folder.appendingPathComponent(slot))
        try Data("a\nb\ntexts/intro.md".utf8).write(to: URL(fileURLWithPath: mac.own.path + "/" + BookSaver.doubtPrefix + slot))
        try markAgain(mac)
        let again = try await mac.open()
        XCTAssertEqual(try kept(again.openNotices), ["texts/intro.md": only])
        await again.close()
    }

    /// A session that has the book open is the only one that writes to it.
    func testABookThatIsOpenHere() async throws {
        let mac = try mac(fixtures.named("staged, and not marked")), session = try await mac.open()
        try markAgain(mac)
        let error = try await refused(mac, "open here")
        XCTAssertEqual(error, .alreadyOpen)
        XCTAssertNil(try PullSign.read(mac.folder.path))
        await session.close()
        let again = try await mac.open()
        XCTAssertNotNil(try StateFolder(existing: mac.electron)?.sync())
        XCTAssertEqual(try StateFolder(existing: mac.electron)?.sync()?.unfinished, false)
        await again.close()
    }

    // MARK: - Signs

    /// Another Mac has begun a pull in this folder. That this one gives up Electron's says nothing of it.
    func testTheSignOfAnotherMacStays() async throws {
        let one = try fixtures.named("a staged file is missing, half-way"), mac = try mac(one), zero = String(repeating: "0", count: 64)
        let text = try XCTUnwrap(BookContent.digest(of: mac.folder.path + "/texts/intro.md")), project = try XCTUnwrap(BookContent.digest(of: mac.folder.path + "/project.json"))
        // The text is as after its pull, the project as before it.
        let files: [[String: String]] = [["path": "texts/intro.md", "was": zero, "became": text], ["path": "project.json", "was": project, "became": zero]]
        let sign: [String: Any] = ["version": 1, "marker": String(repeating: "a", count: 64), "files": files]
        let bytes = try JSONSerialization.data(withJSONObject: sign), place = mac.folder.appendingPathComponent(PullSign.name)
        try bytes.write(to: place)
        for _ in 0..<2 {
            do {
                let session = try await mac.open()
                await session.close()
                XCTFail("opened")
            } catch { XCTAssertEqual(error as? BookError, .unfinishedSync) }
            XCTAssertEqual(try Data(contentsOf: place), bytes)
        }
        // Electron's is given up all the same.
        XCTAssertEqual(try StateFolder(existing: mac.electron)?.sync()?.unfinished, false)
    }

    /// What was given up stays the mixture it was. Its sign, brought back, does not lock the book.
    func testTheSignOfAPullThatWasGivenUp() async throws {
        let one = try fixtures.named("marked"), mac = try mac(one)
        // Some files are placed, and then the rest is lost.
        XCTAssertThrowsError(try PullRun.resume(mac.folder.path, mac.locations, holding: mac.lock(), reader: StagedSnapshots(), probe: { if case .pullPlaced = $0 { throw Stopped() } }))
        let place = mac.folder.appendingPathComponent(PullSign.name), bytes = try Data(contentsOf: place)
        let work = try XCTUnwrap(StateFolder(existing: mac.locations.books.appendingPathComponent(mac.ownWork[0]))), plan = try XCTUnwrap(PullPlan.kept(in: work))
        for file in plan.resources {
            guard let digest = file.after, (try? BookContent.digest(of: mac.folder.path + "/" + file.path)) != digest else { continue }
            try? FileManager.default.removeItem(atPath: mac.electron.path + "/sync/staged/" + digest)
        }
        let session = try await mac.open()
        XCTAssertNotNil(try object(mac.own.bytes("sync/sync.json"))["abandoned"])
        await session.close()
        try bytes.write(to: place)
        XCTAssertEqual(try PullSign.standing(of: mac.folder.path, state: nil), .mixed, "else this shows nothing")
        let again = try await mac.open()
        XCTAssertNil(try PullSign.read(mac.folder.path))
        await again.close()
    }

    /// A folder or a link that has the name of the sign is none, and nobody's to take away.
    func testAFolderOrLinkNamedLikeTheSign() async throws {
        for isLink in [false, true] {
            let mac = try mac(fixtures.named("staged, and not marked")), place = mac.folder.path + "/" + PullSign.name
            let session = try await mac.open()
            await session.close()
            if isLink { try FileManager.default.createSymbolicLink(atPath: place, withDestinationPath: "project.json") } else { try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: false) }
            for access in [BookAccess.readOnly, .edit] {
                let session = try await mac.open(access)
                await session.close()
                XCTAssertNotNil(try BookFiles.infoIfPresent(place))
            }
            // A pull cannot say there what it does, so it does nothing, and names what is in the way.
            try markAgain(mac)
            let error = try await refused(mac, "in the way")
            XCTAssertEqual(error, .syncStuck(.notWritable(PullSign.name)))
            XCTAssertNotNil(try BookFiles.infoIfPresent(place))
        }
    }

    /// Else every file would be replaced before the record turns out to be one that cannot be written.
    func testARecordOfANewerVersion() async throws {
        let mac = try mac(fixtures.named("marked"))
        try replace("\"version\":1", "\"version\":2", mac)
        for _ in 0..<2 {
            let error = try await refused(mac, "a newer record")
            XCTAssertTrue(error.map { "\($0)".contains("Update ImageFlow") } ?? false, "\(String(describing: error))")
        }
        XCTAssertNil(try PullSign.read(mac.folder.path))
        try replace("\"version\":2", "\"version\":1", mac)
        let session = try await mac.open()
        await session.close()
    }

    /// The process ended when the sign was gone and the plan was not. What was kept is said once.
    func testAPlanThatOutlivesItsSign() async throws {
        let mac = try mac(fixtures.named("a text was edited since, at the start"))
        let plan = mac.locations.books.path + "/electron-pull-" + (try FolderIdentity.electronKey(of: mac.folder.path)) + "/" + PullPlan.name
        try BookFiles.$fault.withValue({ call, path in call == .remove && path == plan ? EIO : nil }) { _ = try PullRun.resume(mac.folder.path, mac.locations, holding: mac.lock(), reader: StagedSnapshots()) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: plan))
        XCTAssertNil(try PullSign.read(mac.folder.path))
        for count in 0..<3 {
            let session = try await mac.open()
            XCTAssertEqual(try kept(session.openNotices), count == 0 ? ["texts/intro.md": Data("mine\n".utf8)] : [:], "\(count)")
            XCTAssertEqual(try mac.ownWork, [])
            await session.close()
        }
    }

    // MARK: - A folder that was moved to another disk

    /// Another folder with the same files, and nothing at the old place.
    private func move(_ mac: Mac, copying: Bool = false) throws -> Mac {
        let folder = work.appendingPathComponent("moved-" + UUID().uuidString + ".imageflow", isDirectory: true)
        try FileManager.default.copyItem(at: mac.folder, to: folder)
        if !copying { try FileManager.default.removeItem(at: mac.folder) }
        let key = try FolderIdentity.electronKey(of: folder.path)
        return Mac(folder: folder, locations: mac.locations, electron: mac.electron.deletingLastPathComponent().appendingPathComponent(key, isDirectory: true))
    }
    private func cut(_ mac: Mac, _ isLast: @escaping @Sendable (SaveStep) -> Bool) {
        XCTAssertThrowsError(try PullRun.resume(mac.folder.path, mac.locations, holding: mac.lock(), reader: StagedSnapshots(), probe: { if isLast($0) { throw Stopped() } }))
    }
    /// Whether it can be told that the old folder is gone: not on exFAT.
    private func findsFolders() throws -> Bool {
        var info = statfs()
        guard statfs(work.path, &info) == 0 else { throw BookFiles.failure("Reading", work.path) }
        let type = withUnsafePointer(to: &info.f_fstypename) { $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) } }
        return !["exfat", "msdos"].contains(type)
    }

    /// The pull was begun here, and then the book went to another disk. It is finished there, and Electron's record goes with it.
    func testAFolderThatWasMoved() async throws {
        let one = try fixtures.named("marked"), here = try !findsFolders()
        for isSigned in [true, false] {
            let mac = try mac(one)
            cut(mac) { if case .pullPlaced = $0 { return !isSigned }; return $0 == .pullSigned && isSigned }
            // While the old folder is there, the other is a copy.
            let copy = try move(mac, copying: true)
            for isHere in [false, true] {
                do {
                    let session = try await copy.open(here: isHere)
                    await session.close()
                    XCTFail("the copy was opened")
                } catch { XCTAssertEqual(error as? BookError, .unfinishedSync) }
            }
            let moved = try move(mac)
            do {
                let session = try await moved.open(.readOnly, here: here)
                await session.close()
                XCTFail("opened for reading")
            } catch { XCTAssertEqual(error as? BookError, .unfinishedSync) }
            let session = try await moved.open(here: here)
            try compare(moved, one)
            XCTAssertFalse(FileManager.default.fileExists(atPath: mac.electron.path))
            await session.close()
            let again = try await moved.open()
            await again.close()
        }
    }

    /// The disk of the old folder is not connected: whether it is still there is for the user to say.
    func testAFolderThatMayHaveBeenMoved() async throws {
        let one = try fixtures.named("marked"), mac = try mac(one)
        cut(mac) { if case .pullPlaced = $0 { return true }; return false }
        let work = mac.locations.books.path + "/" + (try mac.ownWork[0]), known = try XCTUnwrap(StateFolder(existing: URL(fileURLWithPath: work)).flatMap(BookHome.read))
        // As `disconnect` of BookTests: the folder was on a volume that no disk here has.
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: work + "/" + BookHome.name))) as? [String: Any])
        var folder = try XCTUnwrap(record["folder"] as? [String: Any])
        folder["volume"] = "00000000-1111-2222-3333-444444444444"
        record["folder"] = folder
        try JSONSerialization.data(withJSONObject: record).write(to: URL(fileURLWithPath: work + "/" + BookHome.name))
        let moved = try move(mac)
        do {
            let session = try await moved.open()
            await session.close()
            XCTFail("opened")
        } catch { XCTAssertEqual(error as? BookError, .unfinishedSyncElsewhere(URL(fileURLWithPath: known.path, isDirectory: true))) }
        let session = try await moved.open(here: true)
        try compare(moved, one)
        await session.close()
    }

    /// The process ends at each step of giving the folder what is known of it. Also of a book that was open here before, whose state goes with it.
    func testCutOffWhileFollowingAFolder() async throws {
        let one = try fixtures.named("marked"), first = try fixtures.named("staged, and not marked"), here = try !findsFolders()
        for isTaken in [false, true] {
            var stops = 0
            for count in 0... {
                let mac = try mac(isTaken ? first : one)
                var id: String?
                if isTaken {
                    let session = try await mac.open()
                    await session.close()
                    id = try mac.own.name
                    try markAgain(mac)
                }
                cut(mac) { if case .pullPlaced = $0 { return true }; return false }
                let moved = try move(mac), calls = Calls(until: count)
                BookFiles.$fault.withValue(calls.pass) { _ = try? PullRun.resume(moved.folder.path, moved.locations, holding: moved.lock(), here: here, reader: StagedSnapshots()) }
                let isDone = !FileManager.default.fileExists(atPath: mac.electron.path)
                let session = try await moved.open(here: here)
                XCTAssertEqual(try StateFolder(existing: moved.electron)?.sync()?.unfinished, false, "\(isTaken), \(count)")
                XCTAssertNil(try PullSign.read(moved.folder.path))
                XCTAssertEqual(try moved.ownWork, [], "\(isTaken), \(count)")
                if let id { XCTAssertEqual(try moved.own.name, id, "\(count)") } else { try compare(moved, one) }
                let question = await session.question
                XCTAssertNil(question, "\(isTaken), \(count)")
                await session.close()
                if isDone { break }
                stops += 1
            }
            XCTAssertGreaterThan(stops, 2)
        }
    }
    /// Lets so many changes to the disk pass, and none after.
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var left: Int
        init(until count: Int) { left = count }
        func pass(_ call: BookFiles.Call, _ path: String) -> Int32? {
            guard [.write, .flush, .rename, .remove].contains(call) else { return nil }
            return lock.withLock {
                left -= 1
                return left < 0 ? EIO : nil
            }
        }
    }

    /// The book was open here before, and its pull is given up at the new place: what this store had last synced is no base for that mixture, as in `testATakenBook`.
    func testAMovedFolderThatIsGivenUp() async throws {
        let mac = try mac(fixtures.named("staged, and not marked")), session = try await mac.open(), id = try mac.own.name
        await session.close()
        XCTAssertNotNil(try object(mac.own.bytes("sync/sync.json"))["lastSynced"])
        try markAgain(mac)
        cut(mac) { $0 == .pullSigned }
        let moved = try move(mac)
        for name in try FileManager.default.contentsOfDirectory(atPath: mac.electron.path + "/sync/staged") { try FileManager.default.removeItem(atPath: mac.electron.path + "/sync/staged/" + name) }
        let again = try await moved.open(here: !findsFolders()), now = try object(moved.own.bytes("sync/sync.json"))
        XCTAssertEqual(try moved.own.name, id)
        XCTAssertNil(now["lastSynced"])
        XCTAssertNotNil(now["abandoned"])
        await again.close()
    }

    /// Electron has a record of the folder at its new place, too, and says there that nothing is unfinished. Neither is thrown away, and the mixture stays refused.
    /// Also when this store was cut off after it had given its folder of the pull the new key: its plan is not of the new record.
    func testAMovedFolderThatElectronKnows() async throws {
        for isRenamed in [false, true] {
            let mac = try mac(fixtures.named("marked"))
            cut(mac) { if case .pullPlaced = $0 { return true }; return false }
            let moved = try move(mac), books = mac.locations.books.path
            if isRenamed { try FileManager.default.moveItem(atPath: books + "/" + mac.ownWork[0], toPath: books + "/electron-pull-" + moved.electron.lastPathComponent) }
            try paint(fixtures.folders[fixtures.named("staged, and not marked").state], moved.electron)
            let before = try look(moved.electron)
            for _ in 0..<2 {
                let error = try await refused(moved, "known to Electron, \(isRenamed)", here: try !findsFolders())
                XCTAssertEqual(error, .unfinishedSync)
            }
            XCTAssertNotNil(try PullSign.read(moved.folder.path))
            XCTAssertEqual(try look(moved.electron), before)
            XCTAssertEqual(try StateFolder(existing: mac.electron)?.sync()?.unfinished, true)
        }
    }

    /// Electron brought the folder to the whole version at its new place. What is left under the old key does not lock it, nor come up again.
    func testAMovedFolderThatElectronFinished() async throws {
        let one = try fixtures.named("marked"), here = try !findsFolders()
        for isRenamed in [false, true] {
            let mac = try mac(one)
            cut(mac) { if case .pullPlaced = $0 { return true }; return false }
            let moved = try move(mac), after = try fixtures.folders[one.after.book], books = mac.locations.books.path
            if isRenamed { try FileManager.default.moveItem(atPath: books + "/" + mac.ownWork[0], toPath: books + "/electron-pull-" + moved.electron.lastPathComponent) }
            for path in book(try look(moved.folder)).keys where after[path] == nil { try FileManager.default.removeItem(atPath: moved.folder.path + "/" + path) }
            for (path, value) in after where value != "/" {
                try? FileManager.default.removeItem(atPath: moved.folder.path + "/" + path)
                try paint([path: value], moved.folder)
            }
            try paint(fixtures.folders[one.after.state], moved.electron)
            let whole = book(try look(moved.folder)), old = try look(mac.electron), work = try mac.ownWork
            for count in 0..<2 {
                let session = try await moved.open(here: here && count == 0), question = await session.question
                XCTAssertNil(question)
                XCTAssertNil(try PullSign.read(moved.folder.path))
                await session.close()
            }
            XCTAssertEqual(book(try look(moved.folder)), whole)
            XCTAssertNotNil(try object(moved.own.bytes("sync/sync.json"))["lastSynced"])
            XCTAssertEqual(try look(mac.electron), old)
            XCTAssertEqual(try mac.ownWork, work)
        }
    }

    /// Electron began a pull there and was cut off itself: that one is ended, as in any folder.
    func testAMovedFolderInWhichElectronWasCutOff() async throws {
        let one = try fixtures.named("marked"), here = try !findsFolders()
        for isRenamed in [false, true] {
            let mac = try mac(one)
            cut(mac) { if case .pullPlaced = $0 { return true }; return false }
            let moved = try move(mac), books = mac.locations.books.path
            if isRenamed { try FileManager.default.moveItem(atPath: books + "/" + mac.ownWork[0], toPath: books + "/electron-pull-" + moved.electron.lastPathComponent) }
            try paint(fixtures.folders[one.state], moved.electron)
            try setRecordTime(moved, Date(timeIntervalSinceNow: 3))
            let session = try await moved.open(here: here)
            await session.close()
            XCTAssertEqual(try StateFolder(existing: moved.electron)?.sync()?.unfinished, false)
            XCTAssertNil(try PullSign.read(moved.folder.path))
            XCTAssertNotNil(try object(moved.own.bytes("sync/sync.json"))["lastSynced"])
            let expected = book(try fixtures.folders[one.after.book]).filter { $0.key != "assets-meta.json" }
            let found = book(try look(moved.folder)).filter { $0.key != "assets-meta.json" }
            XCTAssertEqual(found, expected)
            let again = try await moved.open()
            await again.close()
        }
    }

    /// Without room for the version nothing is begun: no sign, and the book is as it was.
    func testNoRoomForTheVersion() async throws {
        let one = try fixtures.named("marked"), mac = try mac(one), before = book(try look(mac.folder))
        for full in [mac.folder.path, mac.locations.books.path] {
            try PullPreparation.$givenRoom.withValue({ $0.hasPrefix(full) ? 1 << 20 : nil }) {
                XCTAssertThrowsError(try PullRun.resume(mac.folder.path, mac.locations, holding: mac.lock(), reader: StagedSnapshots())) { XCTAssertEqual($0 as? BookError, .syncStuck(.diskFull)) }
            }
            XCTAssertNil(try PullSign.read(mac.folder.path))
            XCTAssertEqual(book(try look(mac.folder)), before)
        }
        let session = try await mac.open()
        try compare(mac, one)
        await session.close()
    }
}
