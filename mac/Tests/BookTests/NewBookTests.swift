import XCTest
@testable import ImageFlowBook

final class NewBookTests: BookTestCase {
    private func new(trusted: [String]? = ["https://maps.example"]) -> NewBook {
        NewBook(documents: ["project.json": Data(Self.project("New", id: nil).utf8), "photos.json": Data("{}\n".utf8), "texts/intro.md": Data()],
                files: ["template/index.tsx": Data("export default {};\n".utf8), "template/fonts/a.woff2": Data([1]), "template/.imageflow-sdk/api.json": Data("{}".utf8)], trusted: trusted, templateHash: "hash")
    }

    func testItIsABookThatCanBeEditedAndIsTrusted() async throws {
        let folder = work.appendingPathComponent("New.imageflow", isDirectory: true)
        try await new().write(to: folder, locations: locations)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: work.path), ["New.imageflow"])
        for name in ["photos", "files"] { XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path), name) }
        XCTAssertEqual(text(folder, "template/.imageflow-sdk/api.json"), "{}")
        let session = try await open(folder), id = await session.bookID, approvals = await session.approvals
        XCTAssertEqual(try self.id(folder), id)
        XCTAssertEqual(TemplateTrust(approvals).sites, ["https://maps.example"])
        try await edit(session, ["project.json": Self.project("Edited", id: id)])
        try await session.save()
        await session.close()

        let other = work.appendingPathComponent("Other.imageflow", isDirectory: true)
        try await new(trusted: nil).write(to: other, locations: locations)
        let asks = try await open(other)
        let trust = TemplateTrust(await asks.approvals)
        XCTAssertFalse(trust.isTrusted)
    }

    func testNothingIsWrittenOverAndNothingIsLeftBehind() async throws {
        let taken = try makeBook("Taken.imageflow"), before = try contents(taken)
        do { try await new().write(to: taken, locations: locations); XCTFail("written") } catch { XCTAssertEqual((error as? CocoaError)?.code ?? .fileWriteFileExists, .fileWriteFileExists) }
        XCTAssertEqual(try contents(taken), before)
        // The disk is full at the template, and at the documents.
        for part in ["index.tsx", "project.json"] {
            let place = work.appendingPathComponent("Failed.imageflow")
            do {
                try await BookFiles.$fault.withValue({ call, path in call == .open && path.contains(BookCopy.prefix) && (path.hasSuffix(part) || part == "project.json" && path.contains(".tmp")) ? ENOSPC : nil }) { try await new().write(to: place, locations: locations) }
                XCTFail("written without \(part)")
            } catch {}
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: work.path), ["Taken.imageflow"])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: locations.books.path).filter { UUID(uuidString: $0) != nil }, [])
        }
    }
}
