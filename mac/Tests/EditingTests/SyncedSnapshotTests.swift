import XCTest
import Foundation
@testable import ImageFlowBook
@testable import ImageFlowBookCore
import ImageFlowBookRules
@testable import ImageFlowEditing

/// `BookSession.takeIn` with versions as a remote has them, of either version of the sync format, and with the edit queue in front of the session.
final class SyncedSnapshotTests: EditingTestCase {
    private func title(_ text: String) -> EditOperation { EditOperation(Record(JObject([("op", .string("set_title")), ("title", .string(text))]))) }

    /// A book folder as this Mac would send it.
    private func state(_ folder: URL) throws -> SyncState {
        func bytes(_ name: String) throws -> [UInt8] { Array(try Data(contentsOf: folder.appendingPathComponent(name))) }
        let project = try bytes("project.json"), content = try BookContent.read(folder.path, owned: SyncState.ownedFiles(ofProject: project))
        func readings(_ files: [String: ContentReading]) -> [ExactString: FileReading] {
            var readings: [ExactString: FileReading] = [:]
            for (path, reading) in files { if case .digest(let digest) = reading { readings[ExactString(path)] = .digest(digest) } else { readings[ExactString(path)] = .missing } }
            return readings
        }
        return try SyncState.read(project: project, photos: bytes("photos.json"), files: readings(content.files), template: readings(content.template))
    }

    /// What another Mac sends that has the book of `folder` and makes `change` to its copy; staged for `session`, and through the bytes of the remote.
    private func version(of folder: URL, for session: BookSession, change: (URL) throws -> Void) async throws -> StagedVersion {
        let here = try state(folder), copy = work.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.copyItem(at: folder, to: copy)
        try change(copy)
        let there = try state(copy), sent = try there.snapshot(following: []), blob = try StateBlob.read(sent.bytes, digest: sent.digest)
        let staging = try await session.stagingFolder()
        for (path, digest) in blob.content.entries {
            let place = staging.appendingPathComponent(try XCTUnwrap(digest.string))
            if !FileManager.default.fileExists(atPath: place.path) { try FileManager.default.copyItem(at: copy.appendingPathComponent(path), to: place) }
        }
        let record = SyncedRecord(commitId: UUID().uuidString.lowercased(), bookId: here.project.string("bookId"), bookStateRevision: there.revision, stateDigest: sent.digest)
        return StagedVersion(try SyncedSnapshot(blob.book), basedOn: here.revision, record: record)
    }

    private func replace(_ old: String, _ new: String, _ folder: URL, _ name: String) throws {
        let file = folder.appendingPathComponent(name), text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains(old), "\(old) in \(name)")
        try Data(text.replacingOccurrences(of: old, with: new).utf8).write(to: file)
    }

    private func saved() async throws -> Open {
        let book = try await open(EditGolden("everything"))
        _ = await book.ask(title("Before"))
        try await book.session.save()
        return book
    }
    /// A book as ImageFlow 1.1 left it.
    private func legacy() async throws -> Open {
        let golden = try EditGolden("everything"), book = try await open(golden)
        await book.session.abandon()
        let project = try XCTUnwrap(JSONParser.parse(golden.legacy.project).object)
        project["title"] = .string("Before")
        if !project.has("bookId") { project["bookId"] = .string(UUID().uuidString.lowercased()) }
        let folder = book.folder
        try Data(JSONText.file(project)).write(to: folder.appendingPathComponent("project.json"))
        try golden.legacy.photos.write(to: folder.appendingPathComponent("photos.json"))
        let again = work.appendingPathComponent("Legacy " + UUID().uuidString + ".imageflow", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: again)
        return try await open(again, book.rules)
    }

    func testASnapshotOfAnotherMacIsTakenIn() async throws {
        let book = try await saved(), old = await book.revision
        let version = try await version(of: book.folder, for: book.session) { copy in
            try self.replace("\"Before\"", "\"After\"", copy, "project.json")
            try Data("export default { new: 1 };\n".utf8).write(to: copy.appendingPathComponent("template/index.tsx"))
        }
        let taken = try await book.session.takeIn(version)
        guard case .applied(let snapshot, let paths) = taken else { return XCTFail("\(taken)") }
        // Both manifests are planned; only what changed is named.
        XCTAssertEqual(paths, ["project.json", "template/index.tsx"])
        XCTAssertEqual(try state(book.folder).revision, version.record.bookStateRevision)
        XCTAssertTrue(String(decoding: snapshot.project, as: UTF8.self).contains("\"After\""))

        // An edit chosen before it, by its own rule.
        let refused = await book.queue.request(EditRequest(basedOn: old, edit: .operations([title("Mine")])))
        XCTAssertNotNil(refused.refusal, "\(refused)")
        let repeated = await book.queue.request(EditRequest(basedOn: old, edit: .operations([title("Mine")]), ifStale: .apply))
        XCTAssertNotNil(repeated.edit, "\(repeated)")
        await book.session.abandon()
    }

    /// Only a template file is another: the manifests keep their bytes, and with them the steps of Undo.
    func testManifestsThatSayTheSameAreNotWritten() async throws {
        let book = try await saved(), project = try book.file("project.json"), photos = try book.file("photos.json")
        let version = try await version(of: book.folder, for: book.session) { copy in
            try Data("new\n".utf8).write(to: copy.appendingPathComponent("template/index.tsx"))
        }
        let taken = try await book.session.takeIn(version)
        guard case .applied(_, let paths) = taken else { return XCTFail("\(taken)") }
        XCTAssertEqual(paths, ["template/index.tsx"])
        XCTAssertEqual(try book.file("project.json"), project)
        XCTAssertEqual(try book.file("photos.json"), photos)
        let history = await book.session.current.history
        XCTAssertTrue(history.canUndo)
        await book.session.abandon()
    }

    /// Where a linked source is on this Mac is nothing another Mac can know.
    func testLinkedSourcesKeepTheirPlaceOnThisMac() async throws {
        let book = try await legacy()
        let project = try XCTUnwrap(JSONSerialization.jsonObject(with: book.file("project.json")) as? [String: Any])
        let id = try XCTUnwrap(project["bookId"] as? String)
        await book.session.abandon()
        var linked = project, texts = project["texts"] as? [String: Any] ?? [:]
        texts["elsewhere"] = ["linked": true, "path": "/Users/me/elsewhere.md"]
        linked["texts"] = texts
        let bytes = try LegacySchema.load(project: Array(JSONSerialization.data(withJSONObject: linked)), photos: Array(book.file("photos.json"))).project
        try Data(JSONText.file(bytes)).write(to: book.folder.appendingPathComponent("project.json"))

        let again = try await open(book.folder, book.rules)
        let version = try await version(of: book.folder, for: again.session) { copy in
            try self.replace("/Users/me/", "/Users/you/", copy, "project.json")
            try self.replace("\"Before\"", "\"After\"", copy, "project.json")
        }
        let taken = try await again.session.takeIn(version)
        guard case .applied = taken else { return XCTFail("\(taken)") }
        let now = String(decoding: try book.file("project.json"), as: UTF8.self)
        XCTAssertTrue(now.contains("/Users/me/elsewhere.md"), now)
        XCTAssertTrue(now.contains("\"After\""))
        XCTAssertTrue(now.contains(id))
        await again.session.abandon()
    }

    /// Edits in the queue that the session has not been asked for yet come first.
    func testEditsInTheQueueComeFirst() async throws {
        let gate = Gate(), golden = try EditGolden("everything"), book = try await open(golden) { TestRules(rules: $0, gate: gate) }
        let start = await book.revision
        let version = try await version(of: book.folder, for: book.session) { copy in
            try Data("new\n".utf8).write(to: copy.appendingPathComponent("template/index.tsx"))
        }
        let answers = (1...3).map { n in book.queue.submit(EditRequest(basedOn: start, edit: .operations([title("Title \(n)")]), label: "Edit \(n)", ifStale: .apply)) }
        let session = book.session
        let taking = Task { try await session.takeIn(version) }
        for n in 1...3 {
            _ = await gate.begun(n)
            await gate.letGo()
        }
        for answer in answers {
            let outcome = try await soon("the edit") { await answer.value }
            XCTAssertNotNil(outcome.edit, "\(outcome)")
        }
        let taken = try await taking.value
        guard case .mergeAgain(let snapshot, let revision) = taken else { return XCTFail("\(taken)") }
        XCTAssertTrue(String(decoding: snapshot.project, as: UTF8.self).contains("Title 3"))
        XCTAssertEqual(revision, try state(book.folder).revision)
        await book.session.abandon()
    }

    /// A version of ImageFlow 1.1 goes into a converted book in the newest format, and into one that nobody has converted as it is.
    func testAVersionOfABookOfImageFlow11IsTakenIntoAConvertedBook() async throws {
        let book = try await legacy(), version = try await version(of: book.folder, for: book.session) { try self.replace("\"Before\"", "\"After\"", $0, "project.json") }
        try await book.session.convert(.convert)
        let converted = try state(book.folder)
        XCTAssertTrue(converted.isNamed(by: version.basedOn), "converted alone it is no other book")
        var mine = StagedVersion(version.book, basedOn: converted.revision, record: version.record)
        let made = try XCTUnwrap(version.book as? SyncedSnapshot).manifests(project: book.file("project.json"), photos: book.file("photos.json"))
        let content = try BookContent.read(book.folder.path, owned: version.book.ownedFiles(made.project))
        mine.stateRevision = try version.book.stateRevision(project: made.project, photos: made.photos, files: content.files, template: content.template)
        let taken = try await book.session.takeIn(mine)
        guard case .applied(_, let paths) = taken else { return XCTFail("\(taken)") }
        XCTAssertEqual(paths, ["project.json"])
        let now = try XCTUnwrap(JSONParser.parse(book.file("project.json")).object)
        XCTAssertEqual(now.number("schemaVersion"), 8)
        XCTAssertEqual(now.string("title"), "After")
        XCTAssertTrue(try state(book.folder).isNamed(by: version.record.bookStateRevision))
        await book.session.abandon()
    }

    func testTwoSpellingsOfOnePathAreRefused() throws {
        let content = JObject([("template/\u{e9}.css", .string(String(repeating: "a", count: 64))), ("template/e\u{301}.css", .string(String(repeating: "b", count: 64)))])
        XCTAssertThrowsError(try SyncedSnapshot(BookVersion(project: JObject([]), photos: JObject([]), content: content))) { XCTAssertTrue($0 is SyncRefusal) }
    }
}
