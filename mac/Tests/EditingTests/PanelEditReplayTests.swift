import XCTest
import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing

/// The edits of the native panels, with Undo and Redo, through the queue and the session: the follower gets the files that the
/// TypeScript rules write. `EditReplayTests` of BookCoreTests replays all commands on the core alone.
final class PanelEditReplayTests: EditingTestCase {
    private static let commands = ["move_spread", "set_parameter", "switch_layout"]

    /// Opening a book for each case takes most of the time. So the cases that leave the book as it is share one, and of the others
    /// the first few of each command and book run, or all of them in the full run (`IMAGEFLOW_FULL_TESTS=1`) or with `IMAGEFLOW_EDITING_REPLAY=all`.
    func testPanelEditsAsTypeScript() async throws {
        let given = ProcessInfo.processInfo.environment, most = given["IMAGEFLOW_FULL_TESTS"] == "1" || given["IMAGEFLOW_EDITING_REPLAY"] == "all" ? Int.max : 6
        var counts: [String: Int] = [:]
        for name in try EditGolden.names() {
            let golden = try EditGolden(name), drawn = Drawn(), shared = try await open(golden, random: RandomBytes { drawn.next($0) })
            for command in Self.commands {
                let cases = try golden.cases(command), writes = { (step: JObject) in step.has("project") || step.has("photos") }
                for item in cases where !item.steps.contains(where: writes) { try await replay(item, of: golden, command, shared, drawn, &counts) }
                let writing = cases.filter { $0.steps.contains(where: writes) }, isRepeating = { (steps: [JObject]) in steps.contains { $0.string("do") == "redo" } }
                for item in writing.prefix(most) + writing.dropFirst(min(most, writing.count)).filter({ isRepeating($0.steps) }).prefix(1) {
                    let drawn = Drawn(), book = try await open(golden, random: RandomBytes { drawn.next($0) })
                    try await replay(item, of: golden, command, book, drawn, &counts)
                    await book.session.abandon()
                }
            }
            await shared.session.abandon()
        }
        print("GOLDEN panel edits through the queue: \(counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        for kind in Self.commands + ["set_parameter of the document", "undo", "redo", "refused"] { XCTAssertGreaterThan(counts[kind] ?? 0, 0, kind) }
    }

    private func replay(_ item: (name: String, steps: [JObject]), of golden: EditGolden, _ command: String, _ book: Open, _ drawn: Drawn, _ counts: inout [String: Int]) async throws {
        let bookID = await book.session.bookID, id = try XCTUnwrap(bookID)
        var last = (project: golden.project, photos: golden.photos)
        for (index, step) in item.steps.enumerated() {
            let place = "\(golden.name)/\(command), \(item.name), step \(index + 1)"
            drawn.start(at: step.number("random").map { Int($0) })
            let edit: EditRequest.Edit
            switch step.string("do") {
            case "undo": edit = .undo
            case "redo": edit = .redo
            default: edit = .operations((step.array("do")?.items ?? []).map { EditOperation(Record($0.object ?? JObject())) })
            }
            let outcome = await book.ask(edit)
            if let code = step.string("refused") {
                let refusal = try XCTUnwrap(outcome.refusal, place)
                XCTAssertEqual(refusal.code, code == "SAVE_REFUSED" ? EditRefusal.failed : code, place)
                counts["refused", default: 0] += 1
                continue
            }
            guard step.has("project") || step.has("photos") else {
                XCTAssertTrue(outcome.isUnchanged, "\(place): \(outcome)")
                continue
            }
            // The store has chosen another id for a book without one than the generator.
            func expected(_ delta: String, _ base: Data, _ before: Data, _ converted: (Data) throws -> Data) throws -> Data {
                guard step.has(delta) else { return before }
                return try converted(Data(String(decoding: try EditGolden.applying(step[delta], to: base), as: UTF8.self).replacingOccurrences(of: golden.newID, with: id).utf8))
            }
            let applied = try XCTUnwrap(outcome.edit, "\(place): \(outcome)")
            last.project = try expected("project", golden.legacy.project, last.project, EditGolden.converted(project:))
            // None of these commands touches photos.json. The TypeScript Undo writes it all the same, in the app's own form if it had another; the
            // store puts files back byte for byte.
            if step.string("do") == nil { last.photos = try expected("photos", golden.legacy.photos, last.photos, EditGolden.converted(photos:)) }
            XCTAssertTrue(applied.follower.project == last.project, "\(place): project.json differs")
            XCTAssertTrue(applied.follower.photos == last.photos, "\(place): photos.json differs")
            XCTAssertFalse(applied.follower.needsReload, place)
            let kind = step.string("do") ?? command
            counts[kind, default: 0] += 1
            if step.array("do")?.items.contains(where: { $0.object?.string("scope") == "document" }) == true { counts["set_parameter of the document", default: 0] += 1 }
        }
    }

    /// The bytes the generator lets the TypeScript rules draw (`countedBytes` of BookCoreTests).
    private final class Drawn: @unchecked Sendable {
        private let lock = NSLock()
        private var at = 0
        func start(at: Int?) { if let at { lock.withLock { self.at = at } } }
        func next(_ count: Int) -> [UInt8] {
            lock.withLock { (0..<count).map { _ in defer { at += 1 }; return UInt8(truncatingIfNeeded: (UInt32(truncatingIfNeeded: at) &* 0x9e37_79b1) >> 16) } }
        }
    }
}
