import XCTest
import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules
import ImageFlowEditing

/// How long an edit takes from the request to its answer, on a book of real size. Not a check: it runs only when
/// `IMAGEFLOW_EDITING_MEASURE` names a folder of cases that the generator made of a copy of a book before it went (#794) (`edits/<name>` with `book.json`, for the
/// declarations) and `IMAGEFLOW_REAL_BOOK` the book, which is only copied. Nothing of its content is printed, also not in a failure.
final class EditingMeasurements: EditingTestCase {
    func testARealBook() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let source = environment["IMAGEFLOW_REAL_BOOK"], let cases = environment["IMAGEFLOW_EDITING_MEASURE"] else {
            throw XCTSkip("IMAGEFLOW_REAL_BOOK and IMAGEFLOW_EDITING_MEASURE name no book")
        }
        let golden = try EditGolden(URL(fileURLWithPath: cases)), folder = work.appendingPathComponent("Copy.imageflow", isDirectory: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: folder)
        let book = try await open(folder, SwiftBookRules(template: golden.declarations)), start = await book.session.current.snapshot
        let spreads = try JSONParser.parse(start.project).object?.array("spreads")?.items.count ?? 0, photos = try JSONParser.parse(start.photos).object?.count ?? 0
        print("MEASURE \(spreads) spreads, \(photos) photos; project.json \(start.project.count / 1024) KB, photos.json \(start.photos.count / 1024) KB")

        for command in ["move_spread", "set_parameter", "switch_layout"] {
            // Those that change the book as it was opened.
            let edits = try golden.cases(command).compactMap { $0.steps.first }.filter { $0.has("project") }
                .map { step in (step.array("do")?.items ?? []).map { EditOperation(Record($0.object ?? JObject())) } }
            var times: [String: [Double]] = [:]
            func time(_ what: String, _ edit: EditRequest.Edit) async -> Bool {
                let request = EditRequest(basedOn: await book.revision, edit: edit), begin = DispatchTime.now().uptimeNanoseconds
                let outcome = await book.queue.request(request)
                times[what, default: []].append(Double(DispatchTime.now().uptimeNanoseconds - begin) / 1e6)
                return outcome.edit?.follower.needsReload == false
            }
            for n in 0..<100 where !edits.isEmpty {
                let isApplied = await time(command, .operations(edits[n % edits.count]))
                guard isApplied else { times[command]?.removeLast(); continue }
                let isUndone = await time("undo", .undo), isRedone = await time("redo", .redo)
                XCTAssertTrue(isUndone && isRedone, "\(command) \(n)")
                _ = await book.ask(.undo)
            }
            for (what, times) in times.sorted(by: { $0.key < $1.key }) where !times.isEmpty {
                let sorted = times.sorted()
                print(String(format: "MEASURE %@ %@: median %.2f ms, 95%% %.2f ms, most %.2f ms (%d times)", command, what == command ? "" : "its " + what,
                             sorted[sorted.count / 2], sorted[sorted.count * 95 / 100], sorted[sorted.count - 1], sorted.count))
            }
        }
        await book.session.abandon()
    }
}
