import CoreGraphics
import Foundation
@testable import ImageFlowLiveEditor
import ImageFlowPageChannel
import XCTest

/// The picture of a sheet that leaves the editor (#539): it ends in every case, the page shows its editors again in every case, and no picture of another state of the sheet is kept.
@MainActor
final class SheetCaptureTests: XCTestCase {
    private static let quick = SheetCapture.Limits(ready: .milliseconds(50), picture: .milliseconds(50), end: .milliseconds(50))
    private let place: [String: Any] = ["x": 1, "y": 2, "width": 30, "height": 20, "pictures": "drawn"]
    private func ready(valid: Bool = true) -> FakePage {
        let fake = FakePage(), place = place
        fake.replies = ["prepareCapture": { _ in place }, "endCapture": { _ in ["valid": valid] }]
        return fake
    }
    /// The words of what became of it. In place of the picture when it was to be one.
    private func outcome(_ fake: FakePage, limits: SheetCapture.Limits = .init()) async -> String {
        do { return String(decoding: try await SheetCapture(of: fake.page, limits: limits).take("a", "r1").png, as: UTF8.self) } catch {
            return (error as? SheetCapture.Problem).map { "\($0)" } ?? (error as? PageFailure)?.code.rawValue ?? "\(type(of: error))"
        }
    }

    func testAPictureIsOfWhereThePageSaysTheSheetIs() async throws {
        let fake = ready()
        var rects: [CGRect] = []
        fake.pictures = { rects.append($0); return Data("sheet".utf8) }
        let preview = try await SheetCapture(of: fake.page).take("a", "r1")
        XCTAssertEqual(preview.png, Data("sheet".utf8))
        XCTAssertEqual(preview.pictures, .drawn)
        XCTAssertEqual(rects, [CGRect(x: 1, y: 2, width: 30, height: 20)])
        XCTAssertEqual(fake.log, ["prepareCapture", "picture", "endCapture"])
    }
    func testAPictureOfASheetThatChangedIsNotKept() async {
        let fake = ready(valid: false)
        let end = await outcome(fake)
        XCTAssertEqual(end, "outdated")
    }

    func testAPageThatDoesNotGetReady() async {
        let fake = FakePage()
        let end = await outcome(fake, limits: Self.quick)
        XCTAssertEqual(end, "timeout")
        XCTAssertEqual(fake.log, ["prepareCapture", "endCapture"], "it may have hidden its editors by then")
    }
    func testAnEngineThatDoesNotAnswer() async {
        let fake = ready()
        fake.pictures = { _ in try await Task.sleep(for: .seconds(60)); return Data() }
        let end = await outcome(fake, limits: Self.quick)
        XCTAssertEqual(end, "slow")
        XCTAssertEqual(fake.log, ["prepareCapture", "picture", "endCapture"])
    }
    /// One that ignores that it is cancelled, as a call into a browser does, holds nothing up either, and its picture is nobody's.
    func testAnEngineThatAnswersTooLate() async {
        let fake = ready()
        var late: CheckedContinuation<Void, Never>?
        fake.pictures = { _ in await withCheckedContinuation { late = $0 }; return Data("late".utf8) }
        let end = await outcome(fake, limits: Self.quick)
        XCTAssertEqual(end, "slow")
        late?.resume()
        fake.pictures = { _ in Data("next".utf8) }
        let next = await outcome(fake)
        XCTAssertEqual(next, "next")
    }
    func testAnEngineThatFails() async {
        struct Given: Error {}
        let fake = ready()
        fake.pictures = { _ in throw Given() }
        let end = await outcome(fake)
        XCTAssertEqual(end, "Given")
        XCTAssertEqual(fake.log.last, "endCapture")
    }
    func testARendererThatEndsWhileThePictureIsTaken() async {
        let fake = ready()
        fake.pictures = { _ in try await Task.sleep(for: .seconds(60)); return Data() }
        let taken = Task { await outcome(fake) }
        await waitUntil("the picture is asked for") { fake.log.contains("picture") }
        fake.page.channel.pageEnded()
        let end = await taken.value
        XCTAssertEqual(end, "page-gone")
    }
    func testAPageThatIsReloadedWhileItGetsReady() async {
        let fake = FakePage()
        let taken = Task { await outcome(fake) }
        await waitUntil("the page is asked") { !fake.asked.isEmpty }
        fake.reload()
        let end = await taken.value
        XCTAssertEqual(end, "page-gone")
    }
    /// The sheets have another order, or the window goes.
    func testACaptureThatIsGivenUp() async {
        for stage in ["prepareCapture", "picture"] {
            let fake = stage == "picture" ? ready() : FakePage()
            fake.pictures = { _ in try await Task.sleep(for: .seconds(60)); return Data() }
            let taken = Task { await outcome(fake) }
            await waitUntil("it is at \(stage)") { fake.log.contains(stage) }
            taken.cancel()
            let end = await taken.value
            XCTAssertEqual(end, "CancellationError", stage)
            XCTAssertEqual(fake.count("endCapture"), 1, stage)
        }
    }
    func testWithoutAPage() async {
        let fake = FakePage(connects: false)
        let end = await outcome(fake)
        XCTAssertEqual(end, "page-gone")
    }
}
