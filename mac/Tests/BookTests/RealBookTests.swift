import XCTest
@testable import ImageFlowBook

/// A book of real size, when `IMAGEFLOW_REAL_BOOK` names one. The book itself is only copied; nothing of its content is
/// printed, also not in a failure.
final class RealBookTests: BookTestCase {
    func testOpenEditSaveAndReopenACopy() async throws {
        guard let source = ProcessInfo.processInfo.environment["IMAGEFLOW_REAL_BOOK"], !source.isEmpty else {
            throw XCTSkip("IMAGEFLOW_REAL_BOOK names no book")
        }
        let folder = work.appendingPathComponent("Copy.imageflow", isDirectory: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: folder)
        // An older book gets its id with the first opening, which is not what is timed.
        try await open(folder).close()
        let before = try contents(folder)
        let clock = ContinuousClock()
        var session: BookSession!
        func note(_ what: String, _ time: Duration) { print("Real book: \(what) \(time.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1))))") }

        note("open", try await clock.measure { session = try await self.open(folder) })
        let first = await session.current.snapshot
        let project = first.project
        // The last brace, so that the edit needs no knowledge of the book.
        let end = try XCTUnwrap(project.lastIndex(of: UInt8(ascii: "}")))
        let edited = project[..<end] + Data(",\"storeTest\":true}\n".utf8)
        let photos = first.photos + Data("\n".utf8)
        note("edit", try await clock.measure { try await self.edit(session, ["project.json": String(decoding: edited, as: UTF8.self)]) })
        note("save, one file", try await clock.measure { try await session.save() })
        try await edit(session, ["project.json": String(decoding: project, as: UTF8.self), "photos.json": String(decoding: photos, as: UTF8.self)])
        note("save, both manifests", try await clock.measure { try await session.save() })

        // Edits while one save follows the other, and without any.
        let stop = Box(false), current = session!
        for saves in [false, true] {
            stop.value = false
            let saving = Task { while saves && !stop.value { try await current.save() } }
            var times: [Duration] = []
            for number in 0..<100 {
                let text = try command(["project.json": String(decoding: number % 2 == 0 ? edited : project, as: UTF8.self)])
                let revision = await current.current.snapshot.revision
                times.append(try await clock.measure { _ = try await current.apply(text, basedOn: revision) })
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            stop.value = true
            try await saving.value
            times.sort()
            note("edit \(saves ? "beside saves" : "alone"), median", times[50])
            note("edit \(saves ? "beside saves" : "alone"), slowest", times[99])
        }
        try await session.save()
        note("look for outside changes", await clock.measure { await session.checkOutside() })
        try await edit(session, ["project.json": String(decoding: project, as: UTF8.self), "photos.json": String(decoding: first.photos, as: UTF8.self)])
        try await session.save()
        XCTAssertTrue(try contents(folder) == before, "the book is not what it was")
        try await edit(session, ["project.json": String(decoding: edited, as: UTF8.self)])
        try await session.save()
        let saved = await session.current.snapshot.documents
        let copy = work.appendingPathComponent("Second.imageflow", isDirectory: true)
        note("copy", try await clock.measure { try await session.copy(to: copy) })
        await session.close()
        note("open the copy", try await clock.measure { session = try await self.open(copy) })
        let photos2 = await session.current.snapshot.photos
        XCTAssertTrue(photos2 == saved["photos.json"], "the copy is not the book")
        await session.close()

        note("open again", try await clock.measure { session = try await self.open(folder) })
        let reopened = await session.current.snapshot.documents
        XCTAssertTrue(reopened == saved, "the reopened book is not what was saved")
        print("Real book: \(first.documents.count) documents, \(first.resources.count) other files")
        await session.close()
    }
}
