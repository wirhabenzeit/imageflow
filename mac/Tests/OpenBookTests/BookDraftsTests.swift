import Foundation
import ImageFlowConcurrency
@testable import ImageFlowOpenBook
import ImageFlowPageChannel
import Synchronization
import XCTest

/// The backups of what is typed on the sheets. They need no window, no page and no app: where their files are and how these are written is given to them.
@MainActor
final class BookDraftsTests: XCTestCase {
    private struct NoSpace: Error {}
    /// A disk that can fail, and that says what it was given.
    private final class Disk: Sendable {
        struct State { var isFull = false, files: [URL: InlineDraftStore] = [:], saves = 0 }
        let state = Mutex(State())
        var drafts: BookDrafts.Disk {
            .init(load: { file in self.state.withLock { $0.files[file] ?? InlineDraftStore() } }, save: { store, file in
                try self.state.withLock { state in
                    state.saves += 1
                    if state.isFull { throw NoSpace() }
                    state.files[file] = store
                }
            })
        }
        var texts: [String] { state.withLock { $0.files.values.flatMap { $0.drafts.values.flatMap { $0 } }.map(\.text).sorted() } }
        var saves: Int { state.withLock { $0.saves } }
        func fill(_ isFull: Bool) { state.withLock { $0.isFull = isFull } }
    }
    private final class Window {}

    private let folder = URL(fileURLWithPath: "/drafts", isDirectory: true), disk = Disk(), one = Window(), other = Window()
    /// `delay`: as long as no test takes, unless it is about that.
    private func make(delay: Duration = .seconds(600), patience: [Duration] = [.seconds(600)]) -> BookDrafts {
        let drafts = BookDrafts(folder: folder, disk: disk.drafts, delay: delay, patience: patience)
        drafts.open(key: "book")
        return drafts
    }
    private func draft(_ text: String, in field: String = "title", session: String = "s1", before: String = "Before") -> EditBarDraft { EditBarDraft(field: field, session: session, text: text, before: before) }

    /// The app ends, or the window closes, before the moment that a change waits for the next has passed.
    func testClosingBeforeTheDelayLosesNothing() async {
        let drafts = make()
        for text in ["N", "Ne", "New"] { drafts.typed(draft(text), in: one) }
        XCTAssertEqual(disk.saves, 0, "no write for every key")
        XCTAssertFalse(drafts.isWritten)
        let isWritten = await drafts.flush()
        XCTAssertTrue(isWritten && drafts.isWritten)
        XCTAssertEqual(disk.texts, ["New"])
        XCTAssertEqual(disk.saves, 1)

        // The page is gone, and nobody waits: it is written at once all the same.
        drafts.typed(draft("Newer"), in: one)
        drafts.closed(in: one)
        await wait { self.disk.texts == ["Newer"] }
    }

    func testTheDelayWritesTheNewestText() async {
        let drafts = make(delay: .milliseconds(20))
        for text in ["a", "ab", "abc"] { drafts.typed(draft(text), in: one) }
        await wait { drafts.isWritten }
        XCTAssertEqual(disk.texts, ["abc"])
    }

    func testAFileThatCannotBeWrittenIsTriedAgain() async {
        let drafts = make(patience: [.milliseconds(20)])
        var problems = 0
        drafts.onProblem = { _ in problems += 1 }
        disk.fill(true)
        drafts.typed(draft("Kept"), in: one)
        let isWritten = await drafts.flush()
        XCTAssertFalse(isWritten)
        drafts.typed(draft("Kept still"), in: one)
        await wait { self.disk.saves > 3 }
        XCTAssertEqual(problems, 1, "said once, and not for each attempt")
        XCTAssertFalse(drafts.isWritten)
        // It is offered from here, although the file never had it.
        drafts.closed(in: one)
        XCTAssertEqual(drafts.recoverable("title", current: "Before")?.text, "Kept still")
        disk.fill(false)
        await wait { drafts.isWritten }
        XCTAssertEqual(disk.texts, ["Kept still"])
        // The next time is another one.
        disk.fill(true)
        drafts.typed(draft("Again", session: "s2"), in: one)
        _ = await drafts.flush()
        XCTAssertEqual(problems, 2)
    }

    /// The backups of one window are not written over by another one, which neither offers nor forgets what is still open there.
    func testTwoWindowsOfOneBook() async {
        let drafts = make()
        drafts.typed(draft("In the first", session: "a"), in: one)
        drafts.typed(draft("In the second", session: "b"), in: other)
        drafts.typed(draft("Another field", in: "subtitle", session: "c"), in: other)
        XCTAssertNil(drafts.recoverable("title", current: "Before").flatMap { $0.session == "a" ? $0 : nil }, "it is open in the first window")
        XCTAssertEqual(drafts.recoverable("title", current: "Before")?.text, "In the second", "the second window has left the field")
        // The first one saves: what is open elsewhere stays.
        drafts.typed(draft("In the second, again", session: "d"), in: other)
        drafts.onSave(EditedDraft(field: "title", session: "a"), text: "In the first")()
        await drafts.flush()
        XCTAssertEqual(disk.texts, ["Another field", "In the second, again"])
        // A second window that opens reads no old file over what is here.
        drafts.open(key: "book")
        drafts.closed(in: other)
        XCTAssertEqual(drafts.recoverable("title", current: "In the first")?.text, "In the second, again")
    }

    func testALateSaveKeepsAnotherWindowsNewerDraftAfterItsPageEnds() async {
        let drafts = make()
        drafts.typed(draft("First", session: "a"), in: one)
        let finish = drafts.onSave(EditedDraft(field: "title", session: "a"), text: "First")
        // The first save is waiting for the page to show it. The second page ends before that reply.
        drafts.typed(draft("Second", session: "b"), in: other)
        drafts.closed(in: other)
        await drafts.flush()
        finish()
        await drafts.flush()
        XCTAssertEqual(disk.texts, ["Second"])
        XCTAssertEqual(make().recoverable("title", current: "First")?.text, "Second")
    }

    func testWhatTheBookHasNeedsNoBackup() async {
        let drafts = make()
        drafts.typed(draft("Saved"), in: one)
        drafts.onSave(EditedDraft(field: "title", session: "s1"), text: "Saved")()
        // The editor shows the text until the sheet is drawn with it.
        drafts.typed(draft("Saved"), in: one)
        drafts.closed(in: one)
        XCTAssertNil(drafts.recoverable("title", current: "Before"))
        // What was typed while the text before it was on its way is not in the book.
        drafts.typed(draft("Saved", session: "s2"), in: one)
        drafts.typed(draft("Saved, and more", session: "s2"), in: one)
        drafts.onSave(EditedDraft(field: "title", session: "s2"), text: "Saved")()
        drafts.closed(in: one)
        XCTAssertEqual(drafts.recoverable("title", current: "Saved")?.text, "Saved, and more")
        // Typed back to what it was.
        drafts.typed(draft("x", in: "other", session: "s3"), in: one)
        drafts.typed(draft("Before", in: "other", session: "s3"), in: one)
        drafts.closed(in: one)
        XCTAssertNil(drafts.recoverable("other", current: "Before"))
    }

    func testAnOfferThatWasAnsweredDoesNotComeAgain() async throws {
        let drafts = make()
        drafts.typed(draft("Older", session: "s1"), in: one)
        drafts.closed(in: one)
        drafts.typed(draft("Newer", session: "s2"), in: one)
        drafts.closed(in: one)
        let offered = try XCTUnwrap(drafts.recoverable("title", current: "Before"))
        XCTAssertEqual(offered.text, "Newer")
        XCTAssertNil(drafts.recoverable("nothing typed", current: ""))
        drafts.forget(offered, of: "title")
        XCTAssertEqual(drafts.recoverable("title", current: "Before")?.text, "Older")
        XCTAssertNil(drafts.recoverable("title", current: "Older"), "the field has it")
    }

    /// The files of the app as it is installed, and what an earlier version left there.
    func testTheFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-drafts-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date().timeIntervalSince1970 * 1000, file = InlineDraftStore.file(in: folder, bookKey: "book")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"title":[{"session":"old","text":"From 1.2","before":"","at":\#(now)},{"session":1}],"gone":[{"session":"x","text":"t","before":"","at":5}],"bad":7}"#.utf8).write(to: file)
        let first = BookDrafts(folder: folder)
        first.open(key: "book")
        XCTAssertNil(first.recoverable("title", current: ""), "one field that is no list makes the file unreadable, as before")
        try Data(#"{"title":[{"session":"old","text":"From 1.2","before":"","at":\#(now)},{"session":1}],"gone":[{"session":"x","text":"t","before":"","at":5}]}"#.utf8).write(to: file)
        let drafts = BookDrafts(folder: folder)
        drafts.open(key: "book")
        XCTAssertEqual(drafts.recoverable("title", current: "")?.text, "From 1.2")
        XCTAssertNil(drafts.recoverable("gone", current: ""), "older than a month")
        drafts.typed(draft("Ünïcode / \"quoted\"", in: "caption", session: "new"), in: one)
        await drafts.flush()
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        let next = BookDrafts(folder: folder)
        next.open(key: "book")
        XCTAssertEqual(next.recoverable("caption", current: "")?.text, "Ünïcode / \"quoted\"")
        // The last one gone, the file goes with it.
        for (field, current) in [("caption", ""), ("title", "")] { if let found = next.recoverable(field, current: current) { next.forget(found, of: field) } }
        await next.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        // A folder that cannot be made is a problem that is told, and the text stays.
        try Data().write(to: folder.appendingPathComponent("no folder"))
        let stuck = BookDrafts(folder: folder.appendingPathComponent("no folder/drafts"))
        stuck.open(key: "book")
        stuck.typed(draft("Here"), in: one)
        let isWritten = await stuck.flush()
        XCTAssertFalse(isWritten)
        stuck.closed(in: one)
        XCTAssertEqual(stuck.recoverable("title", current: "")?.text, "Here")
    }

    private func wait(_ what: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let end = ContinuousClock.now + .seconds(10)
        while !what() {
            guard ContinuousClock.now < end else { return XCTFail("waited for nothing", file: file, line: line) }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}
