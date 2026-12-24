import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync

/// A book that the Electron app and this one take turns with, over a sync folder (Fixtures/make-electron-book.mjs).
final class ElectronBookTests: EngineTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    /// What Electron sent first is in the book here already; the later version is pulled. Then this Mac sends, and Electron takes that and sends again.
    func testBothTakeTurns() async throws {
        let fixture = Self.fixtures.appendingPathComponent("electron-book"), shared = work.appendingPathComponent("Shared", isDirectory: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("remote"), to: shared)
        let sent = try object(Data(contentsOf: fixture.appendingPathComponent("sent.json"))) as? [String: [String: String]] ?? [:]
        let (first, last) = (try XCTUnwrap(sent["first"]), try XCTUnwrap(sent["last"]))
        let folder = work.appendingPathComponent("Studio/Book.imageflow", isDirectory: true)
        for (path, text) in first {
            let place = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: place)
        }
        let bookID = try XCTUnwrap(object(Data(XCTUnwrap(first["project.json"]).utf8))["bookId"] as? String)
        store = FolderStore(root: shared)
        let headers = try await commits(bookID)
        XCTAssertEqual(headers.map(\.title.text), ["From Electron", "From Electron, later"])
        let later = shared.appendingPathComponent("books/\(bookID)/snapshots/\(headers[1].commitID).json"), aside = work.appendingPathComponent("later.json")
        try FileManager.default.moveItem(at: later, to: aside)

        let mac = try await mac("Studio", folder)
        // Electron's state revision is ours: no conflict, and nothing sent.
        let joined = try await inSync(mac.engine.start())
        XCTAssertEqual([joined.pulled.count, joined.pushed.count], [1, 0])
        XCTAssertEqual(joined.changed, [])

        try FileManager.default.moveItem(at: aside, to: later)
        let pulled = try await inSync(mac.engine.sync())
        XCTAssertEqual(pulled.pulled, [headers[1].commitID])
        XCTAssertEqual(pulled.pushed, [])
        try assertHas(mac, last)
        let facts = try mac.json("assets-meta.json")["assets"] as? [String: [String: Any]]
        let digest = try XCTUnwrap(facts?["shore"]?["digest"] as? String), preview = await mac.pictures.preview(of: digest)
        XCTAssertNotNil(preview)

        try await mac.title("From Swift")
        try await mac.write("texts/intro.md", "Hello\n\nThere, once more\n")
        let pushed = try await inSync(mac.engine.sync())
        XCTAssertEqual(pushed.pushed.count, 1)
        try await mac.session.save()
        let answer = try electron("continue", shared)
        XCTAssertEqual(answer["tips"] as? Int, 1)
        try assertHas(mac, XCTUnwrap(answer["found"] as? [String: String]))
        let back = try await inSync(mac.engine.sync())
        XCTAssertEqual([back.pulled.count, back.pushed.count], [1, 0])
        try assertHas(mac, XCTUnwrap(answer["sent"] as? [String: String]))
        XCTAssertEqual(try mac.title(), "From Swift, and Electron")
    }
    /// The manifests say the same; every other file has the same bytes.
    private func assertHas(_ mac: Mac, _ files: [String: String], line: UInt = #line) throws {
        XCTAssertGreaterThan(files.count, 5, line: line)
        for (path, text) in files {
            if path.hasSuffix(".json") { XCTAssertEqual(try mac.json(path), try object(Data(text.utf8)), path, line: line) } else { XCTAssertEqual(try mac.text(path), text, path, line: line) }
        }
    }
    private func electron(_ mode: String, _ folder: URL) throws -> NSDictionary {
        let root = Self.fixtures.appendingPathComponent("../../../..").standardizedFileURL
        let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node"] + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { $0 + "/node" }
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("node_modules/esbuild").path), let program = node.first(where: FileManager.default.isExecutableFile) else {
            throw XCTSkip("The rest needs node and the repository's node_modules.")
        }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = [Self.fixtures.appendingPathComponent("make-electron-book.mjs").path, mode, folder.path]
        process.standardOutput = pipe
        try process.run()
        let answer = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        // The app may print a line of its own first.
        return try object(Data(answer.split(separator: 0x0A).last ?? answer[...]))
    }
}
