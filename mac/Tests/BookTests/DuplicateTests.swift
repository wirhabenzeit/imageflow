import XCTest
@testable import ImageFlowBook

/// Duplicate with a new title and with files from elsewhere, and the end of a template's trust.
final class DuplicateTests: BookTestCase {
    private static let approvals = #"{"photo:two":{"path":"/x/two.jpg"},"trust:book":{"path":"trusted"},"network:https://tiles.example":{"path":"https://tiles.example","hash":"h"}}"#

    private func opened() async throws -> (folder: URL, session: BookSession, original: URL) {
        let folder = try makeBook()
        for (path, text) in ["mirror.json": "{}", "mirror/texts/a.md": "Mirrored", "photos/one.jpg": "photo one"] {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        let session = try await open(folder), state = await session.stateFolder
        try Data(Self.approvals.utf8).write(to: try XCTUnwrap(state).appendingPathComponent("approvals.json"))
        let original = work.appendingPathComponent("two.jpg")
        try Data("photo two".utf8).write(to: original)
        return (folder, session, original)
    }
    private func approvals(of folder: URL) async throws -> String? {
        let session = try await open(folder), found = await session.approvals
        await session.close()
        return found.map { String(decoding: $0, as: UTF8.self) }
    }

    func testACopyWithAllFilesNeedsNothingFromElsewhere() async throws {
        let (folder, session, original) = try await opened(), before = try contents(folder), copy = work.appendingPathComponent("Copy.imageflow")
        try await session.copy(to: copy) { book in
            var changes = CopyChanges(documents: book.documents, files: [FileToCopy(original: original.path, path: "photos/two-1/two.jpg")], isWhole: true)
            changes.documents["texts/taken/note.md"] = Data("Taken in".utf8)
            return changes
        }
        XCTAssertEqual(try contents(folder), before)
        XCTAssertEqual(["photos/two-1/two.jpg", "photos/one.jpg", "texts/taken/note.md", "mirror.json", "mirror/texts/a.md"].map { text(copy, $0) }, ["photo two", "photo one", "Taken in", nil, nil])
        // The user's trust in the template goes along; the permission to read a file elsewhere is not needed any more.
        let kept = TemplateTrust(try await approvals(of: copy).map { Data($0.utf8) })
        XCTAssertEqual([kept.sites, [String(kept.isTrusted)]], [["https://tiles.example"], ["true"]])
        let linked = work.appendingPathComponent("Linked.imageflow")
        try await session.copy(to: linked)
        let all = try await approvals(of: linked)
        XCTAssertEqual(all, Self.approvals)
        XCTAssertEqual(text(linked, "mirror/texts/a.md"), "Mirrored")
        await session.close()
    }

    /// The disk is full in the middle, or the book has changed since: there is no half of a copy, and the book is as it was.
    func testACopyThatFailsLeavesNothing() async throws {
        let (folder, session, original) = try await opened(), before = try contents(folder), copy = work.appendingPathComponent("Copy.imageflow")
        let files = [FileToCopy(original: original.path, path: "photos/two-1/two.jpg")], there = try FileManager.default.contentsOfDirectory(atPath: work.path).sorted()
        let states = try FileManager.default.contentsOfDirectory(atPath: locations.books.path).sorted()
        for stop in ["two-1/two.jpg", "project.json", "photos/one.jpg"] {
            let error = await BookFiles.$fault.withValue({ call, path in call == .write && path.contains("/" + BookCopy.prefix) && path.hasSuffix(stop) ? ENOSPC : nil }) {
                do { try await session.copy(to: copy) { CopyChanges(documents: $0.documents, files: files, isWhole: true) }; return nil as Error? } catch { return error }
            }
            // The files of the book itself are clones, for which that call only says when to try again.
            if stop == "project.json" { XCTAssertNotNil(error, stop) }
            if error == nil { try FileManager.default.removeItem(at: copy) } else { XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path), stop) }
        }
        struct Changed: Error {}
        do { try await session.copy(to: copy) { _ in throw Changed() }; XCTFail("it was made") } catch is Changed {}
        try FileManager.default.removeItem(at: original)
        do { try await session.copy(to: copy) { CopyChanges(documents: $0.documents, files: files, isWhole: true) }; XCTFail("it was made") } catch {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: work.path).sorted(), there.filter { $0 != "two.jpg" })
        XCTAssertTrue(Set(states).isSubset(of: try FileManager.default.contentsOfDirectory(atPath: locations.books.path)))
        XCTAssertEqual(try contents(folder), before)
        await assertThrows(.invalidChange("photos/../x is no place for a file.")) { try await session.copy(to: copy) { CopyChanges(documents: $0.documents, files: [FileToCopy(original: folder.path, path: "photos/../x")]) } }
        await session.close()
    }

    /// Another program makes a folder of that name while the copy is written. An empty one would give way to a plain rename.
    func testACopyTakesNoPlaceThatWasTakenMeanwhile() async throws {
        let (_, session, _) = try await opened(), copy = work.appendingPathComponent("Copy.imageflow"), before = try contents(work)
        await BookFiles.$fault.withValue({ _, path in
            if path.contains("/" + BookCopy.prefix) { try? FileManager.default.createDirectory(at: copy, withIntermediateDirectories: false) }
            return nil
        }) { do { try await session.copy(to: copy); XCTFail("it was made") } catch {} }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: copy.path), [])
        XCTAssertEqual(try contents(work), before)
        await session.close()
    }

    func testTrustCanBeTakenBack() async throws {
        let (folder, session, _) = try await opened()
        try await session.trustTemplate(["https://other.example"], hash: "h")
        // Interrupted before the record is replaced: it is the old one, and the next try takes the trust back.
        let error = await BookFiles.$fault.withValue({ _, path in path.contains("approvals.json") ? EIO : nil }) { do { try await session.stopTrustingTemplate(); return nil as Error? } catch { return error } }
        XCTAssertNotNil(error)
        var now = await session.approvals
        XCTAssertEqual(TemplateTrust(now).sites, ["https://tiles.example", "https://other.example"])
        try await session.stopTrustingTemplate()
        now = await session.approvals
        XCTAssertEqual(now, Data(#"{"photo:two":{"path":"/x/two.jpg"}}"#.utf8))
        await session.close()
        let kept = try await approvals(of: folder)
        XCTAssertEqual(kept, #"{"photo:two":{"path":"/x/two.jpg"}}"#)
    }
}
