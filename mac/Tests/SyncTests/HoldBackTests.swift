import ImageFlowSettings
import XCTest
@testable import ImageFlowBook
import ImageFlowBookCore
import ImageFlowSync
import ImageFlowSyncSchedule
import ImageFlowSyncSetup

/// What an export waits for before it begins: that no synced version comes in any more.
final class HoldBackTests: ScheduleTestCase {
    func testWhoIsCancelledWaitsForNoVersionThatIsBeingPutInPlace() async throws {
        let app = app(try await pair().0)
        try await app.open()
        try await Self.assertCancelled(app)
    }
    @MainActor
    private static func assertCancelled(_ app: App) async throws {
        let session = app.mac.session!, model = await BookSyncModel.following(app.id, session, in: FakeApp(app.scheduler), window: FakeWindow())
        // As while a version is put in place: nothing can be held back.
        XCTAssertTrue(session.openEdits.hold())
        var isOver = false
        let waiting = Task {
            await model.holdBack()
            isOver = true
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(isOver)
        waiting.cancel()
        let began = ContinuousClock.now
        await waiting.value
        XCTAssertLessThan(ContinuousClock.now - began, .seconds(3), "It would go on for 10 s")
        XCTAssertFalse(model.isHoldingBack)
        // The next one waits until it can.
        let next = Task { await model.holdBack() }
        try await Task.sleep(for: .milliseconds(100))
        session.openEdits.letGo()
        await next.value
        XCTAssertTrue(model.isHoldingBack)
    }
}

@MainActor
private final class FakeApp: SyncApp {
    let scheduler: SyncScheduler
    init(_ scheduler: SyncScheduler) { self.scheduler = scheduler }
    var setting: SyncSetting? { nil }
    var place: String? { nil }
    func asked() throws -> (place: String, storage: SyncStorageID) { throw CancellationError() }
    func formerStorage(_ remoteID: String) async -> SyncRemote? { nil }
    func syncTemplates() {}
    func userFinished(_ id: OpenBookID) {}
    func agentFinished(_ id: OpenBookID) {}
}
/// Its user is at work.
@MainActor
private final class FakeWindow: BookSyncWindow {
    let name = "Book", isOpen = true, isUserAtWork = true, focusedText: String? = nil
    func report(_ words: String) {}
    func present(_ error: any Error) {}
    func ask(_ question: SyncQuestion) async -> Int { 0 }
    func conflictQuestion(_ choices: ConflictChoices, isNew: Bool) -> (any ConflictQuestion)? { nil }
    func names(for divergence: SyncDivergence) async -> ConflictNames? { nil }
    func reveal(_ folder: URL) {}
    func showSyncSettings() {}
    func convertForSync() async throws -> Bool { false }
    func ended() {}
}
