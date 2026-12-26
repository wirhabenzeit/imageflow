import os
import XCTest
@testable import ImageFlowBook

/// Files from elsewhere on their way into a book, and what the book may read outside its folder.
final class BookImportTests: BookTestCase {
    private let path = "photos/ph-0123abcd-012-a.jpg"
    private func original(_ name: String = "a.jpg", _ text: String = "a photo") throws -> String {
        try write(text, work, name)
        return work.appendingPathComponent(name).path
    }
    private var photos: String { "{ \"one\": { \"path\": \"photos/one.jpg\" }, \"ph-0123abcd-012\": { \"path\": \"\(path)\" } }\n" }
    private func staging(_ folder: URL) throws -> [String] { try BookFiles.names(in: folder.path).filter { $0.hasPrefix(BookPath.stagingPrefix) } }
    private func records() throws -> [String] { try BookFiles.names(in: stateFolder().path).filter { $0.hasPrefix("import-") } }

    func testACopyIsWholeAndNoEdit() async throws {
        let folder = try makeBook(), from = try original(), session = try await open(folder), before = await session.current
        XCTAssertEqual(chmod(from, 0o444), 0)
        XCTAssertEqual(utimes(from, [timeval(tv_sec: 1_000_000_000, tv_usec: 0), timeval(tv_sec: 1_000_000_000, tv_usec: 0)]), 0)
        try await session.copyIn([FileToCopy(original: from, path: path)])
        XCTAssertEqual(text(folder, path), "a photo")
        let info = try BookFiles.info(folder.path + "/" + path)
        XCTAssertEqual(info.st_mode & 0o777, 0o644)
        XCTAssertEqual(info.st_mtimespec.tv_sec, 1_000_000_000)
        XCTAssertEqual(try staging(folder), [])
        let after = await session.current
        XCTAssertEqual([after.snapshot.documents, before.snapshot.documents].map { $0["photos.json"] }, [Data(Self.photos.utf8), Data(Self.photos.utf8)])
        XCTAssertEqual(after.history, before.history)

        // A save that does not list it yet keeps the record; the one that does drops it.
        try await edit(session, ["texts/intro.md": "Mine"])
        try await session.save()
        XCTAssertEqual(try records().count, 1)
        try await edit(session, ["photos.json": photos])
        try await session.save()
        XCTAssertEqual(try records(), [])
        // Undo leaves the file, for Redo.
        _ = try await session.undo()
        try await session.save()
        XCTAssertEqual(text(folder, path), "a photo")
        await session.close()
        try await visit(folder)
        XCTAssertEqual(text(folder, path), "a photo")
    }

    func testCopyingThatIsCancelledLeavesNothing() async throws {
        let folder = try makeBook(), session = try await open(folder), before = try contents(folder)
        let files = try (0..<3).map { FileToCopy(original: try original("\($0).jpg"), path: "photos/ph-0123abcd-01\($0)-a.jpg") }
        let count = OSAllocatedUnfairLock(initialState: 0)
        do {
            try await session.copyIn(files, copied: { done in count.withLock { $0 = done } }, isWanted: { count.withLock { $0 < 2 } })
            XCTFail("copied")
        } catch { XCTAssert(error is CancellationError) }
        XCTAssertEqual(count.withLock { $0 }, 2)
        XCTAssertEqual(try contents(folder), before)
        XCTAssertEqual(try staging(folder), [])
        XCTAssertEqual(try records(), [])
        await session.close()
    }

    func testAFolderThatIsForgotten() async throws {
        let session = try await open(try makeBook())
        for name in ["one", "two"] { try await session.approve([], lookingIn: "/x/" + name) }
        try await session.approve([], forgetting: ["/x/one"])
        let approved = await session.approvals, kept = try XCTUnwrap(approved)
        let approvals = String(decoding: kept, as: UTF8.self)
        XCTAssertFalse(approvals.contains("/x/one"))
        XCTAssertTrue(approvals.contains("folder:/x/two") || approvals.contains("folder:\\/x\\/two"), approvals)
        await session.close()
    }

    func testWhatIsRefusedIsTakenOutAgain() async throws {
        let folder = try makeBook(), files = [FileToCopy(original: try original(), path: path)], session = try await open(folder)
        try await session.copyIn(files)
        await session.takeOut(files)
        XCTAssertNil(text(folder, path))
        XCTAssertEqual(text(folder, "photos/one.jpg"), "not really a photo")
        XCTAssertEqual(try records(), [])
        // Not what the book lists.
        try await session.copyIn(files)
        try await edit(session, ["photos.json": photos])
        await session.takeOut(files)
        XCTAssertEqual(text(folder, path), "a photo")
        await session.close()
    }

    /// A parameter file with another name has both until the book on disk says the new one.
    func testASecondNameForAFile() async throws {
        let folder = try makeBook()
        func project(_ path: String) -> String { Self.project("Walks").replacingOccurrences(of: "\"spreads\":", with: "\"files\": { \"walk\": \"\(path)\" },\n  \"spreads\":") }
        try write(project("files/walk.gpx"), folder, "project.json")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("files"), withIntermediateDirectories: true)
        try write("a walk", folder, "files/walk.gpx")
        let session = try await open(folder), names = { try BookFiles.names(in: folder.path + "/files").sorted() }
        let made = try await session.duplicate(resource: "files/walk.gpx", as: "files/ridge.gpx"), copy = try XCTUnwrap(made)
        XCTAssertEqual(try names(), ["ridge.gpx", "walk.gpx"])
        XCTAssertEqual(text(folder, "files/ridge.gpx"), "a walk")
        XCTAssertEqual(try staging(folder), [])
        // Not a name that is taken, and nothing outside the folders for such files.
        for (from, to) in [("files/walk.gpx", "files/ridge.gpx"), ("files/walk.gpx", "texts/walk.md"), ("files/none.gpx", "files/new.gpx")] {
            do { _ = try await session.duplicate(resource: from, as: to); XCTFail(to) } catch {}
        }
        // Neither book lists it; then one of them does, first the open one and then the one on disk.
        await session.drop(.old, of: copy)
        XCTAssertEqual(try names(), ["ridge.gpx", "walk.gpx"])
        try await edit(session, ["project.json": project("files/ridge.gpx")])
        for name in [BookSession.Name.old, .new] { await session.drop(name, of: copy) }
        XCTAssertEqual(try names(), ["ridge.gpx", "walk.gpx"])
        try await session.save()
        for name in [BookSession.Name.old, .new] { await session.drop(name, of: copy) }
        XCTAssertEqual(try names(), ["ridge.gpx"])
        await session.close()
    }

    func testAllOrNone() async throws {
        let folder = try makeBook(), good = FileToCopy(original: try original(), path: path), session = try await open(folder), before = try contents(folder)
        for bad in [FileToCopy(original: work.path + "/none.jpg", path: "photos/ph-0123abcd-999-b.jpg"), FileToCopy(original: good.original, path: "../ph-0123abcd-999-b.jpg"),
                    FileToCopy(original: good.original, path: "photos/one.jpg"), FileToCopy(original: good.original, path: "template/index.tsx")] {
            do { try await session.copyIn([good, bad]); XCTFail(bad.path) } catch {}
            XCTAssertEqual(try contents(folder), before, bad.path)
            XCTAssertEqual(try records(), [])
        }
        // The disk is full while the copies get their names.
        let moves = Box(0)
        await BookFiles.$fault.withValue({ call, name in
            guard call == .rename, name.hasSuffix(".jpg") else { return nil }
            moves.value += 1
            return moves.value == 2 ? ENOSPC : nil
        }) {
            do { try await session.copyIn([good, FileToCopy(original: good.original, path: "photos/ph-0123abcd-999-b.jpg")]); XCTFail("full") } catch {}
        }
        XCTAssertEqual(try contents(folder), before)
        await session.close()
        let reader = try await open(folder, access: .readOnly)
        do { try await reader.copyIn([good]); XCTFail("read-only") } catch {}
        do { try await reader.approve([SourceGrant(key: "photo:one", path: "/x")]); XCTFail("read-only") } catch {}
        await reader.close()
    }

    /// The app went before the book on disk listed the copies: the next opening takes them away, and nothing else.
    func testAnImportThatWasCutShort() async throws {
        let folder = try makeBook(), from = try original()
        try await visit(folder)
        let before = try contents(folder), state = try XCTUnwrap(try StateFolder(existing: stateFolder()))
        let made = try BookImport.staged([FileToCopy(original: from, path: path)], in: folder.path, state)
        XCTAssertEqual(try staging(folder).count, 1)
        try await visit(folder)
        XCTAssertEqual(try contents(folder), before)
        XCTAssertEqual(try records(), [])
        _ = made

        let moved = try BookImport.staged([FileToCopy(original: from, path: path)], in: folder.path, state)
        try moved.moveIn(folder.path)
        try await visit(folder)
        XCTAssertEqual(try contents(folder), before)

        let listed = try BookImport.staged([FileToCopy(original: from, path: path)], in: folder.path, state)
        try listed.moveIn(folder.path)
        try write(photos, folder, "photos.json")
        try await visit(folder)
        XCTAssertEqual(text(folder, path), "a photo")
        XCTAssertEqual(try records(), [])
    }

    private func copies(_ names: [String], of id: String = "one") -> [FileToCopy] { names.map { FileToCopy(original: work.path + "/" + $0, path: FileToCopy.path(in: "photos", of: id, named: "a.jpg"), isExact: true) } }

    func testACopyIntoTheBookThatWasCutShort() async throws {
        let folder = try makeBook()
        _ = try original("a", "photo a")
        try await visit(folder)
        let before = try contents(folder), state = try XCTUnwrap(try StateFolder(existing: stateFolder())), files = copies(["a", "a"])
        _ = try BookImport.staged(files, in: folder.path, state)
        try await visit(folder)
        XCTAssertEqual(try contents(folder), before)
        try BookImport.staged(files, in: folder.path, state).moveIn(folder.path)
        try await visit(folder)
        XCTAssertEqual(try contents(folder), before)
        XCTAssertEqual(try BookFiles.names(in: folder.path + "/photos"), ["one.jpg"], "not even the folders stay")
        XCTAssertEqual(try records(), [])
        // The book on disk lists one of them. What somebody has put beside the other stays.
        try BookImport.staged(files, in: folder.path, state).moveIn(folder.path)
        try write("{ \"one\": { \"path\": \"\(files[0].path)\" } }\n", folder, "photos.json")
        let other = (files[1].path as NSString).deletingLastPathComponent
        try write("mine", folder, other + "/note.txt")
        try await visit(folder)
        XCTAssertEqual(text(folder, files[0].path), "photo a")
        XCTAssertNil(text(folder, files[1].path))
        XCTAssertEqual(text(folder, other + "/note.txt"), "mine")
        XCTAssertEqual(text(work, "a"), "photo a")
    }

    func testAnOriginalThatChangesWhileItIsCopied() async throws {
        let folder = try makeBook(), from = try original("a", "photo a"), session = try await open(folder), before = try contents(folder), files = copies(["a"])
        let times = Box(0), limit = Box(1)
        let writing: @Sendable (String) -> Void = { path in
            times.value += 1
            if times.value <= limit.value { try? Data("photo a, version \(times.value)".utf8).write(to: URL(fileURLWithPath: path)) }
        }
        try await BookImport.$whileCopying.withValue(writing) { try await session.copyIn(files) }
        XCTAssertEqual(text(folder, files[0].path), "photo a, version 1", "the second try has the newer one")
        await session.takeOut(files)
        (times.value, limit.value) = (0, .max)
        await BookImport.$whileCopying.withValue(writing) {
            do { try await session.copyIn(files); XCTFail("it never ends") } catch { XCTAssertTrue(error.localizedDescription.contains("changed while it was copied"), "\(error)") }
        }
        XCTAssertEqual(times.value, 3)
        XCTAssertEqual(try contents(folder), before)
        XCTAssertEqual(try records(), [])
        XCTAssertEqual(text(work, "a"), "photo a, version 3", "the original is as its program left it")
        _ = from
        await session.close()
    }

    /// The answer about the template is in the state of the book, not in its folder, and is there when the book is opened again.
    func testTrustInTheTemplateIsKept() async throws {
        let folder = try makeBook(), session = try await open(folder), site = "https://tiles.example"
        let before = try contents(folder)
        try await session.approve([SourceGrant(key: "photo:one", path: "/a.jpg")])
        try await session.trustTemplate([site], hash: "a")
        await session.close()
        let again = try await open(folder), kept = await again.approvals
        XCTAssertEqual(TemplateTrust(kept).sites, [site])
        XCTAssertTrue(TemplateTrust(kept).isTrusted)
        XCTAssertEqual(kept.flatMap(JSONObject.init)?.ordered.map(\.key), ["photo:one", "network:" + site, "trust:book"])
        XCTAssertEqual(try contents(folder), before)
        await again.close()
        let reader = try await open(folder, access: .readOnly)
        do { try await reader.trustTemplate([site], hash: nil); XCTFail("read-only") } catch {}
        await reader.close()
    }
}
