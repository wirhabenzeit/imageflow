import XCTest
@testable import ImageFlowBook

/// A Markdown file outside the book that the text editor writes in place.
final class LinkedTextTests: BookTestCase {
    private struct Broken: Error {}
    private func original(_ text: String = "Old words.\n") throws -> String {
        try write(text, work, "note.md")
        return work.appendingPathComponent("note.md").path
    }
    private func read(_ path: String) -> String? { FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) } }
    private func records() throws -> [String] { try BookFiles.names(in: stateFolder().path).filter { $0.hasPrefix("linked-text-") } }

    func testAFileKeepsAllButItsWords() async throws {
        let folder = try makeBook(), path = try original(), session = try await open(folder), before = try BookFiles.info(path)
        XCTAssertEqual(chmod(path, 0o640), 0)
        XCTAssertEqual(setxattr(path, "com.apple.metadata:_kMDItemUserTags", "tag", 3, 0, 0), 0)
        XCTAssertEqual(link(path, path + ".second"), 0)
        for next in ["Longer words than there were before.\n", "Short.\n", ""] {
            try await session.write(next, toLinked: path, expecting: try LinkedText.read(path))
            XCTAssertEqual(read(path), next)
        }
        let after = try BookFiles.info(path)
        XCTAssertEqual([after.st_ino, UInt64(after.st_mode & 0o777), UInt64(after.st_nlink)], [before.st_ino, 0o640, 2])
        XCTAssertEqual(after.st_birthtimespec.tv_nsec, before.st_birthtimespec.tv_nsec)
        XCTAssertEqual(getxattr(path, "com.apple.metadata:_kMDItemUserTags", nil, 0, 0, 0), 3)
        XCTAssertEqual(try records(), [])
        await session.close()
    }

    func testAFileThatChangedIsNotWritten() async throws {
        let folder = try makeBook(), path = try original(), session = try await open(folder), seen = try LinkedText.read(path)
        func refused(_ expected: LinkedText.Problem, line: UInt = #line) async {
            do { try await session.write("Mine", toLinked: path, expecting: seen); XCTFail("written", line: line) } catch { XCTAssertEqual(error as? LinkedText.Problem, expected, line: line) }
        }
        try write("Theirs", work, "note.md")
        await refused(.changed)
        XCTAssertEqual(read(path), "Theirs")
        // The same words in another writing are other bytes.
        try write("e\u{301}", work, "note.md")
        do { try await session.write("x", toLinked: path, expecting: "é"); XCTFail("written") } catch { XCTAssertEqual(error as? LinkedText.Problem, .changed) }
        try write(seen, work, "note.md")
        XCTAssertEqual(chmod(path, 0o444), 0)
        await refused(.readOnly("note.md"))
        // Nor through a link that has taken its place.
        try FileManager.default.moveItem(atPath: path, toPath: path + ".real")
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: path + ".real")
        do { try await session.write("x", toLinked: path, expecting: seen); XCTFail("written") } catch {}
        XCTAssertEqual(read(path + ".real"), seen)
        XCTAssertEqual(try records(), [])
        await session.close()
    }

    func testAFailedWritePutsTheOldWordsBack() async throws {
        let folder = try makeBook(), path = try original(), session = try await open(folder)
        for moment in LinkedText.Moment.allCases where moment != .recorded {
            do {
                try await LinkedText.$probe.withValue({ if $0 == moment { throw Broken() } }) { try await session.write("Other words, and more of them.\n", toLinked: path, expecting: "Old words.\n") }
                XCTFail("written")
            } catch { XCTAssert(error is Broken) }
            XCTAssertEqual(read(path), "Old words.\n")
            XCTAssertEqual(try records(), [])
        }
        await session.close()
    }

    func testAWriteThatWasCutShortIsFinished() async throws {
        let folder = try makeBook(), path = try original()
        for (old, new) in [("Old words.\n", "Quite a lot of new words, longer than those.\n"), (String(repeating: "Long old text. ", count: 200), "Short"), ("Old words.\n", "New words!\n")] {
            for moment in LinkedText.Moment.allCases {
                try write(old, work, "note.md")
                var session = try await open(folder)
                do {
                    try await LinkedText.$probe.withValue({ if $0 == moment { throw LinkedText.Ended() } }) { try await session.write(new, toLinked: path, expecting: old) }
                    XCTFail("written")
                } catch { XCTAssert(error is LinkedText.Ended) }
                await session.close()
                session = try await open(folder)
                let said = await session.recoverLinkedTexts()
                XCTAssertEqual(read(path), new, "\(moment)")
                XCTAssertEqual(said, moment == .written || moment == .flushed ? [] : [.finished("note.md")], "\(moment)")
                XCTAssertEqual(try records(), [])
                await session.close()
            }
        }
    }

    func testAFileThatWasChangedAfterwardsIsLeftAlone() async throws {
        let folder = try makeBook(), path = try original()
        func cutShort() async throws {
            let session = try await open(folder)
            do { try await LinkedText.$probe.withValue({ if $0 == .half { throw LinkedText.Ended() } }) { try await session.write("What I typed.", toLinked: path, expecting: "Old words.\n") } } catch {}
            await session.close()
        }
        for gone in [false, true] {
            try write("Old words.\n", work, "note.md")
            try await cutShort()
            if gone { try FileManager.default.removeItem(atPath: path) } else { try write("Somebody else’s words.", work, "note.md") }
            let session = try await open(folder), said = await session.recoverLinkedTexts()
            guard case .changed("note.md", let copy)? = said.first else { return XCTFail("\(said)") }
            XCTAssertEqual(read(path), gone ? nil : "Somebody else’s words.")
            XCTAssertEqual(read(copy.path), "What I typed.")
            let again = await session.recoverLinkedTexts()
            XCTAssertEqual(again, [])
            await session.close()
        }
    }

    func testOnlyTextThatCanBeWrittenAgainIsRead() throws {
        XCTAssertEqual(try LinkedText.text(Data([0xEF, 0xBB, 0xBF, 0x61, 0x0D, 0x0A])).unicodeScalars.count, 4)
        XCTAssertThrowsError(try LinkedText.text(Data([0x61, 0xE9]))) { XCTAssertEqual($0 as? LinkedText.Problem, .notUTF8) }
        XCTAssertThrowsError(try LinkedText.text(Data(count: LinkedText.maximum + 1))) { XCTAssertEqual($0 as? LinkedText.Problem, .tooLarge) }
    }

    func testTypingIsOneStepOfUndo() async throws {
        let folder = try makeBook(), session = try await open(folder), before = await session.current.snapshot.documents["texts/intro.md"]
        func type(_ text: String, _ run: String?) async throws {
            let now = await session.current.snapshot
            _ = try await session.apply(try command(["texts/intro.md": text]), basedOn: now.revision, terms: EditTerms(run: run))
        }
        func words() async -> String? { await session.current.snapshot.documents["texts/intro.md"].map { String(decoding: $0, as: UTF8.self) } }
        try await type("One", "a")
        try await type("One two", "a")
        try await type("One two three", "b")
        _ = try await session.undo()
        var now = await words()
        XCTAssertEqual(now, "One two")
        // What was taken back is not typed on.
        try await type("One two and", "a")
        _ = try await session.undo()
        now = await words()
        XCTAssertEqual(now, "One two")
        _ = try await session.undo()
        let first = await session.current
        XCTAssertEqual(first.snapshot.documents["texts/intro.md"], before)
        XCTAssertFalse(first.history.canUndo)
        _ = try await session.redo()
        now = await words()
        XCTAssertEqual(now, "One two")
        await session.close()
    }
}
