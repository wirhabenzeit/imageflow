import XCTest
@testable import ImageFlowBookCore

/// Version 3 of the sync format beside version 2 (docs/decisions/0020-sync-format-3.md).
final class SyncVersionTests: XCTestCase {
    private func sync(_ name: String) throws -> Golden { try Golden.named("sync/" + name) }

    /// The samples of the RFC itself. What the TypeScript wrote is in `SnapshotTests`.
    func testCanonicalJSONIsRFC8785() throws {
        let golden = try sync("canonical-rfc8785")
        func number(_ bits: String) throws -> Double { Double(bitPattern: try XCTUnwrap(UInt64(bits, radix: 16))) }
        XCTAssertEqual(golden.items("numbers").count, 24)
        for sample in golden.items("numbers").compactMap(\.array?.strings) { XCTAssertEqual(String(decoding: try CanonicalJSON.bytes(Value.number(number(sample[0]))), as: UTF8.self), sample[1], sample[0]) }
        for bits in golden.items("refused").compactMap(\.string) { XCTAssertThrowsError(try CanonicalJSON.bytes(Value.number(number(bits))), bits) }
        let object = try XCTUnwrap(golden.content.object("object")), sorting = try XCTUnwrap(golden.content.object("sorting"))
        XCTAssertEqual(try CanonicalJSON.bytes(JSONParser.parse(Array((object.string("text") ?? "").utf8))).map { String(format: "%02x", $0) }.joined(), object.string("bytes"))
        // Not parsed again: a record of this app has keys that are numbers first, as JavaScript does.
        let sorted = String(decoding: try CanonicalJSON.bytes(JSONParser.parse(Array((sorting.string("text") ?? "").utf8))), as: UTF8.self)
        let order = try XCTUnwrap(sorting.array("order")?.strings), places = order.compactMap { sorted.range(of: "\"" + $0 + "\"")?.lowerBound }
        XCTAssertEqual(places.count, order.count)
        XCTAssertEqual(places, places.sorted())
    }

    func testHeaders() throws {
        for item in try sync("v3/header").cases {
            let bytes = Array((item.string("stored") ?? "").utf8), what = item.string("what") ?? ""
            let found: String
            do {
                let header = try CommitHeader.read(bytes)
                if let header { XCTAssertEqual(try header.encoded(), bytes, what) }
                found = header == nil ? "none" : "header"
            } catch SyncFormatError.newer { found = "newer" }
            XCTAssertEqual(found, item.string("reads"), what)
        }
        // A title is cut between two characters, and not by their UTF-16 units.
        let digest = String(repeating: "a", count: 64), id = "11111111-2222-4333-8444-555555555555"
        func header(_ format: Int?) throws -> CommitHeader {
            try CommitHeader(commitID: id, bookID: id, parents: [], bookStateRevision: digest, createdAt: "2026-12-01T10:20:30.000Z", title: String(repeating: "🏔", count: 500), stateDigest: digest, bookFormat: format)
        }
        XCTAssertEqual(try header(8).title.text.unicodeScalars.count, 400)
        XCTAssertEqual(try header(nil).title.text.unicodeScalars.count, 200)
    }
    /// A commit of version 3 that joins one of version 2 has its time in the form of version 3.
    func testJoinedAcrossVersions() throws {
        let digest = String(repeating: "a", count: 64)
        func header(_ letter: String, _ time: String, format: Int?) throws -> CommitHeader {
            let id = String(repeating: letter, count: 8) + "-2222-4333-8444-555555555555"
            return try CommitHeader(commitID: id, bookID: id, parents: [], bookStateRevision: digest, createdAt: time, title: "T", stateDigest: digest, bookFormat: format)
        }
        for (time, exact) in [("2026-12-01T10:20:30Z", "30.000Z"), ("2026-12-01T10:20:30.5Z", "30.500Z"), ("2026-12-01T10:20:30.123456Z", "30.123Z")] {
            let parents = try [header("a", "2026-12-01T10:20:00.000Z", format: 8), header("b", time, format: nil)]
            let joined = try CommitHeader(joining: parents, bookStateRevision: digest, title: "T", stateDigest: digest, bookFormat: 8)
            XCTAssertTrue(joined.createdAt.hasSuffix(exact), joined.createdAt)
            XCTAssertEqual(try CommitHeader.read(joined.encoded()), joined)
            XCTAssertEqual(try CommitHeader(joining: parents, bookStateRevision: digest, title: "T", stateDigest: digest, bookFormat: 8), joined)
        }
    }

    // MARK: Revisions

    private struct Book { let id: String, legacy: SyncState, converted: SyncState, rev2: String, rev3: String }
    private func readings(_ content: JObject, _ isTemplate: Bool) -> [ExactString: FileReading] {
        Dictionary(uniqueKeysWithValues: content.entries.filter { $0.key.hasPrefix("template/") == isTemplate }.map { (ExactString($0.key), .digest($0.value.string ?? "")) })
    }
    private func books(_ golden: Golden) throws -> [Book] {
        let content = try XCTUnwrap(golden.content.object("content"))
        return try golden.items("states").compactMap(\.object).map { item in
            let old = (JSONText.file(try XCTUnwrap(item.object("project"))), JSONText.file(try XCTUnwrap(item.object("photos")))), new = try XCTUnwrap(item.object("converted"))
            let made = try XCTUnwrap(LegacyConversion.files(project: old.0, photos: old.1)), converted = try BookSchema.load(project: made.project, photos: made.photos)
            XCTAssertTrue(same(converted.project, new.object("project").map(Record.init)) && same(converted.photos, new.object("photos").map(Record.init)), "the conversion of \(item.string("id") ?? "")")
            return Book(id: item.string("id") ?? "", legacy: try SyncState(LegacySchema.load(project: old.0, photos: old.1), files: readings(content, false), template: readings(content, true)),
                        converted: try SyncState(converted, files: readings(content, false), template: readings(content, true)), rev2: item.string("rev2") ?? "", rev3: item.string("rev3") ?? "")
        }
    }

    func testRevisionsOfBothVersions() throws {
        let golden = try sync("v3/revision"), books = try books(golden)
        for book in books {
            XCTAssertEqual(book.legacy.revision, book.rev2, book.id)
            XCTAssertEqual(book.converted.revision, book.rev3, book.id)
            // A conversion alone is no edit, whichever version the commit has, and on whichever side of it the book is.
            for state in [book.legacy, book.converted] { for revision in [book.rev2, book.rev3] { XCTAssertTrue(state.isNamed(by: revision), "\(book.id), \(state.isLegacy), \(revision == book.rev2)") } }
        }
        // The two rules tell the same books apart, but for one that no released version writes.
        let exception = Set(golden.content.array("exception")?.strings ?? [])
        for one in books {
            for other in books where one.id != other.id {
                let pair: Set = [one.id, other.id], isException = pair.contains("with a member of a linked text that is not known") && one.rev2 == other.rev2
                if pair == exception { XCTAssertTrue(isException) }
                XCTAssertEqual(one.rev2 == other.rev2, isException || one.rev3 == other.rev3, "\(one.id) and \(other.id)")
                XCTAssertEqual(one.converted.isNamed(by: other.rev3), one.rev3 == other.rev3)
                XCTAssertEqual(one.converted.isNamed(by: other.rev2), one.rev2 == other.rev2)
            }
        }
        let worked = try XCTUnwrap(books.first { $0.id == "worked" })
        XCTAssertEqual(try worked.legacy.snapshot(following: []).digest, golden.content.string("blobOfVersion1"))
        // The conversion of the book, of the book on a Mac without its files, and of its snapshot is one.
        let blobs = try books.prefix(3).map { try $0.converted.snapshot(following: []).digest }
        XCTAssertEqual(Set(blobs + [try SyncState(worked.legacy.portable.converted()).snapshot(following: []).digest]).count, 1)
    }

    func testAHeaderAndItsSnapshot() throws {
        for item in try sync("v3/pairing").cases {
            let bytes = Array((item.string("blob") ?? "").utf8), header = try CommitHeader.read(Array((item.string("header") ?? "").utf8))
            let revision = Result { try StateBlob.read(bytes, digest: ContentDigest.of(bytes)).revision(for: XCTUnwrap(header)) }
            XCTAssertEqual((try? revision.get()) != nil, item["fits"]?.bool, item.string("what") ?? "")
            if case .failure(let error) = revision { XCTAssertTrue([.notItsCommit, .unreadable].contains(error as? SyncFormatError), "\(error)") }
        }
    }
    /// What would not come back as it was sent is not sent.
    func testASnapshotThatDoesNotGiveTheBookBack() throws {
        let book = try XCTUnwrap(books(sync("v3/revision")).first), (blob, bytes, digest) = try book.converted.snapshot(following: [])
        XCTAssertEqual(blob.bookFormat, 8)
        XCTAssertNil(try book.legacy.snapshot(following: []).blob.bookFormat)
        XCTAssertTrue(SyncState.givesBack(bytes, digest, book.rev3))
        XCTAssertFalse(SyncState.givesBack(bytes, digest, book.rev2))
        func changed(_ change: (JObject, JObject) -> Void) throws -> Bool {
            let (project, photos) = (blob.project.object, blob.photos.object)
            change(project, photos)
            let other = StateBlob(project: Record(project), photos: Record(photos), content: blob.content), (bytes, digest) = try other.encoded()
            return SyncState.givesBack(bytes, digest, try StateRevision.of(project: other.project, photos: other.photos, content: blob.content))
        }
        XCTAssertTrue(try changed { project, _ in project["title"] = .string("Autumn") })
        XCTAssertFalse(try changed { project, _ in project["title"] = .string(" Autumn") }, "it is read without the space")
        XCTAssertFalse(try changed { project, _ in project["spreads"] = nil })
        XCTAssertFalse(try changed { _, photos in photos.object("p1")?["linked"] = nil; photos.object("p1")?["path"] = .string("/Users/anna/a.jpg") })
        // Another spelling of the same values.
        let spaced = Array(String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: #""version":2"#, with: #""version": 2"#).utf8)
        XCTAssertFalse(SyncState.givesBack(spaced, ContentDigest.of(spaced), book.rev3))
    }

    // MARK: The merge

    /// Versions of both formats are merged in the newest, and where nobody changed anything the format is no difference.
    func testVersionsOfBothFormats() throws {
        let books = try books(sync("v3/revision")), base = books[0].legacy.portable, caption = books[4], title = books[5]
        var made: Set<String> = []
        for local in [title.legacy, title.converted] {
            for remote in [caption.converted, caption.legacy] where local.version == .three || remote.version == .three {
                for base in [base, base.converted()] {
                    let merged = try mergeBooks(base: base, local: local.portable, remote: remote.portable)
                    XCTAssertEqual(merged.conflicts.count, 0, "\(merged.conflicts.map(\.id))")
                    XCTAssertEqual(merged.project.string("title"), "Autumn")
                    XCTAssertEqual(merged.photos["p1"]?.record?.string("caption"), "Harbour at night")
                    XCTAssertEqual(merged.photos["p1"]?.record?["linked"]?.record?.string("name"), "DSC_0042.jpg")
                    made.insert(try SyncState(BookVersion(merged: merged, content: base.content)).snapshot(following: []).digest)
                }
            }
        }
        XCTAssertEqual(made.count, 1, "whatever the formats were")
        XCTAssertEqual(try mergeBooks(base: base, local: title.legacy.portable, remote: caption.legacy.portable).project.number("schemaVersion"), 1, "books that nobody converted stay as they are")
        // Another name for the same source is no edit.
        let renamed = books[3].converted
        XCTAssertEqual(try mergeBooks(base: base, local: title.converted.portable, remote: renamed.portable).conflicts.count, 0)
    }

    /// Two Macs with other languages order the parents of a commit, and so name it, alike.
    func testTheOrderOfCommits() throws {
        func byLocale(_ a: String, _ b: String) -> Bool { a.compare(b, options: [], range: nil, locale: Locale(identifier: "en_US")) == .orderedDescending }
        func check(_ all: [String], _ what: String) {
            for a in all { for b in all where byLocale(a, b) != CommitHistory.isAfter(a, b) { XCTFail("\(what): \(a) and \(b)") } }
        }
        let golden = try sync("order")
        for list in ["ids", "times"] {
            let texts = golden.items(list).compactMap(\.string)
            XCTAssertEqual(texts.shuffled().sorted { CommitHistory.isAfter($1, $0) }, texts)
            check(texts, list)
        }
        check((0..<300).map { _ in UUID().uuidString.lowercased() }, "IDs")
        check((0..<300).map { _ in String(format: "2026-%02d-%02dT%02d:%02d:%02d.%03dZ", Int.random(in: 1...12), Int.random(in: 1...28), Int.random(in: 0...23), Int.random(in: 0...59), Int.random(in: 0...59), Int.random(in: 0...999)) }, "times")
        // The one difference, which no writer makes and version 3 refuses.
        let capitals = golden.items("capitals").compactMap(\.string)
        XCTAssertTrue(CommitHistory.isAfter(capitals[1], capitals[0]) && byLocale(capitals[0], capitals[1]))
    }
}
