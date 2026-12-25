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

    /// The old name is to go, but has to wait for its turn, and meanwhile the book lists it again, as Redo may.
    func testANameThatIsListedAgainBeforeItGoes() async throws {
        let folder = try makeBook()
        func project(_ path: String) -> String { Self.project("Walks").replacingOccurrences(of: "\"spreads\":", with: "\"files\": { \"walk\": \"\(path)\" },\n  \"spreads\":") }
        try write(project("files/walk.gpx"), folder, "project.json")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("files"), withIntermediateDirectories: true)
        try write("a walk", folder, "files/walk.gpx")
        let session = try await open(folder), made = try await session.duplicate(resource: "files/walk.gpx", as: "files/ridge.gpx"), copy = try XCTUnwrap(made)
        try await edit(session, ["project.json": project("files/ridge.gpx")])
        try await session.save()

        let (within, begun) = AsyncStream<Void>.makeStream(), letting = DispatchSemaphore(value: 0)
        let holding = Task { try await session.replaceResources { _ in begun.finish(); letting.wait() } }
        for await _ in within {}
        let dropping = Task { await session.drop(.old, of: copy) }
        while await session.waiting.files == 0 { await Task.yield() }
        try await edit(session, ["project.json": project("files/walk.gpx")])
        letting.signal()
        try await holding.value
        await dropping.value
        XCTAssertEqual(text(folder, "files/walk.gpx"), "a walk")
        try await session.save()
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

    /// `approvals.json` as desktop/source-access.ts has it.
    func testApprovals() async throws {
        let folder = try makeBook(), session = try await open(folder)
        var heard = 0
        let listening = Task { () -> Int in var count = 0; for await _ in await session.durability { count += 1 }; return count }
        try await session.approve([SourceGrant(key: "file:f", path: "/a/f.csv", accept: [".csv"]), SourceGrant(key: "photo:one", path: "/a/\"1\".jpg")])
        try await session.approve([SourceGrant(key: "file:f", path: "/b/f.csv", accept: [".csv", ".tsv"])], lookingIn: "/b")
        let written = text(try stateFolder(), "approvals.json"), held = await session.approvals
        XCTAssertEqual(written, #"{"file:f":{"path":"/b/f.csv","accept":[".csv",".tsv"]},"photo:one":{"path":"/a/\"1\".jpg"},"folder:/b":{"path":"/b"}}"#)
        XCTAssertEqual(held, written.map { Data($0.utf8) })
        for n in 1...8 { try await session.approve([], lookingIn: "/\(n)") }
        try await session.approve([], lookingIn: "/3")
        let latest = await session.approvals, all = try XCTUnwrap(latest.flatMap(JSONObject.init)).ordered.map(\.key)
        XCTAssertEqual(all, ["file:f", "photo:one", "folder:/1", "folder:/2", "folder:/4", "folder:/5", "folder:/6", "folder:/7", "folder:/8", "folder:/3"])
        await session.close()
        heard = await listening.value
        XCTAssertGreaterThan(heard, 0)
        let again = try await open(folder), kept = await again.approvals
        XCTAssertEqual(kept.flatMap(JSONObject.init)?.ordered.map(\.key), all)
        await again.close()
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

    func testFactsOfAPictureThatLeftGo() async throws {
        let folder = try makeBook(), session = try await open(folder)
        await session.record(pictureFacts: ["one": Data("{\"a\":1}".utf8), "two": Data("{\"b\":1}".utf8)])
        await session.record(pictureFacts: ["one": nil, "none": nil])
        let file = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("assets-meta.json"))) as? [String: Any])
        XCTAssertEqual((file["assets"] as? [String: Any])?.keys.sorted(), ["two"])
        await session.close()
    }
}
