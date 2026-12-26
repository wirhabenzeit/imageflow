import XCTest
@testable import ImageFlowBook

/// Files that the book does not use any more: which these are, and that none goes that anything can bring back.
final class UnusedFileTests: BookTestCase {
    private struct Full: LocalizedError { var errorDescription: String? { "The Trash is full." } }
    /// Stands in for the Trash.
    private var bin: URL { work.appendingPathComponent("Bin") }
    private func trash() throws -> @Sendable (URL) throws -> Void {
        let bin = self.bin
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        return { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) }
    }
    private func book() throws -> URL {
        let folder = try makeBook()
        try FileManager.default.removeItem(at: folder.appendingPathComponent("texts/old.md"))
        for name in ["photos", "texts", "files", "photos/mine", "photos/one-0123abcd"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true) }
        return folder
    }
    private func photos(_ path: String) -> String { "{ \"one\": { \"path\": \"photos/one.jpg\" }, \"two\": { \"path\": \"\(path)\" } }\n" }

    func testWhatIsUnused() async throws {
        let folder = try book()
        try write("a large one", folder, "photos/ph-0123abcd-012-Old.jpg")
        try write("x", folder, "texts/loose.md")
        try write("copy", folder, "photos/one-0123abcd/one.jpg")
        // Not ImageFlow's, not whole, or not seen.
        for path in ["photos/mine/a.jpg", "photos/.hidden", "photos/b.tmp", "photos/.DS_Store", "other.jpg"] { try write("mine", folder, path) }
        try FileManager.default.createSymbolicLink(atPath: folder.path + "/files/link.gpx", withDestinationPath: "/etc/hosts")
        // Whatever a string is for: a field of a later version keeps its file too, in another writing of its name.
        try write("a", folder, "files/Caf\u{e9}.gpx")
        try write(Self.project("Walks").replacingOccurrences(of: "\"spreads\":", with: "\"later\": [{ \"x\": \"files/CAFE\u{301}.gpx\" }],\n  \"spreads\":"), folder, "project.json")
        let session = try await open(folder), unused = await session.unusedFiles()
        XCTAssertEqual(unused.map(\.path), ["photos/ph-0123abcd-012-Old.jpg", "photos/one-0123abcd/one.jpg", "texts/loose.md"])
        XCTAssertEqual(unused.map(\.name), ["Old.jpg", "one.jpg", "loose.md"])
        XCTAssertEqual(unused.map(\.size), [11, 4, 1])
        let removed = try await session.remove(unused: unused, trash: trash())
        XCTAssertEqual(removed.files, unused)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: bin.path).sorted(), ["loose.md", "one.jpg", "ph-0123abcd-012-Old.jpg"])
        // The folder that ImageFlow made for the copy goes with it, and what the user put there stays.
        XCTAssertEqual(try BookFiles.names(in: folder.path + "/photos").sorted(), [".DS_Store", ".hidden", "b.tmp", "mine", "one.jpg"])
        let after = await session.unusedFiles(), current = await session.current
        XCTAssertEqual(after, [])
        XCTAssertNil(current.snapshot.documents["texts/loose.md"])
        XCTAssertNil(current.outsideChange)
        await session.close()
    }

    func testWhatUndoAndRedoCanBringBackStays() async throws {
        let folder = try book(), path = "photos/ph-0123abcd-012-a.jpg"
        try write("a photo", folder, path)
        try write(photos(path), folder, "photos.json")
        let session = try await open(folder)
        try await edit(session, ["photos.json": Self.photos])
        // Undo has it, and so has Revert to Last Opened.
        var unused = await session.unusedFiles()
        XCTAssertEqual(unused, [])
        await session.close()

        let again = try await open(folder)
        unused = await again.unusedFiles()
        XCTAssertEqual(unused.map(\.path), [path])
        // Listed again by an edit, and only Redo knows it then.
        try await edit(again, ["photos.json": photos(path)])
        _ = try await again.undo()
        let now = await again.unusedFiles()
        XCTAssertEqual(now, [])
        let removed = try await again.remove(unused: unused, trash: trash())
        XCTAssertEqual(removed.files, [])
        XCTAssertEqual(removed.kept.map(\.file.path), [path])
        XCTAssertEqual(text(folder, path), "a photo")
        await again.close()
    }

    func testWhatRevertLooksForAndWhatIsOnDiskStays() async throws {
        let folder = try book(), path = "photos/two-0123abcd/a.jpg", later = "photos/ph-0123abcd-012-b.jpg"
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("photos/two-0123abcd"), withIntermediateDirectories: true)
        for own in [path, later] { try write("a photo", folder, own) }
        try write("{ \"one\": { \"path\": \"photos/one.jpg\" }, \"two\": { \"path\": \"/elsewhere/a.jpg\", \"linked\": true } }\n", folder, "photos.json")
        let session = try await open(folder)
        // Copied into the book, which is no step of Undo, and then removed, so that no step names the copy.
        try await edit(session, ["photos.json": photos(path)], undoable: false)
        try await edit(session, ["photos.json": Self.photos], undoable: false)
        try await session.save()
        var unused = await session.unusedFiles()
        XCTAssertEqual(unused.map(\.path), [later])
        // Another program writes that it uses the other one, which nobody has noticed yet.
        try write(photos(later), folder, "photos.json")
        unused = await session.unusedFiles()
        XCTAssertEqual(unused, [])
        await session.close()
    }

    func testAFileThatChangedOrCannotGoStays() async throws {
        let folder = try book()
        for name in ["a", "b", "c"] { try write("a photo", folder, "photos/\(name).jpg") }
        let session = try await open(folder), unused = await session.unusedFiles(), move = try trash()
        XCTAssertEqual(unused.count, 3)
        // Written between the list and the user's answer.
        try write("a newer photo", folder, "photos/a.jpg")
        let removed = try await session.remove(unused: unused) { if $0.lastPathComponent == "b.jpg" { throw Full() } else { try move($0) } }
        XCTAssertEqual(removed.files.map(\.path), ["photos/c.jpg"])
        XCTAssertEqual(removed.kept.map(\.file.path), ["photos/a.jpg", "photos/b.jpg"])
        XCTAssertEqual(removed.kept.last?.reason, "The Trash is full.")
        XCTAssertEqual(text(folder, "photos/a.jpg"), "a newer photo")
        XCTAssertEqual(text(folder, "photos/b.jpg"), "a photo")
        await session.close()
    }
}
