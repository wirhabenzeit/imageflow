import ImageFlowUI
import XCTest
@testable import ImageFlowUpdates

@MainActor
final class AppUpdaterTests: XCTestCase {
    private final class Installer: UpdateInstaller {
        var prepared: [String] = [], installed = 0, isVerifying = false
        var problem: (any Error)?, hold: CheckedContinuation<Void, Never>?, holds = false
        func prepare(_ release: UpdateRelease, progress: @escaping @MainActor (Double?) -> Void) async throws {
            prepared.append(release.version)
            progress(0.5)
            if holds { isVerifying = true; await withCheckedContinuation { hold = $0 }; isVerifying = false }
            if let problem { throw problem }
        }
        func install() async { installed += 1 }
    }
    private let release: UpdateRelease = {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/update-feed.json")
        return try! UpdateRelease((JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any])["release"])
    }()
    private var installer = Installer(), asked: [UpdateChannel] = [], quits = 0, goesOn: (@MainActor () -> Void)?, answer: Result<UpdateFeed.Choice, any Error> = .success(.current)
    private func updater(automatic: Bool = false, interval: TimeInterval = 3600) -> AppUpdater {
        let state = UpdatesState()
        state.isAutomatic = automatic
        return AppUpdater(state: state, installer: installer, interval: interval, quit: { self.quits += 1; self.goesOn = $0 }) { self.asked.append($0); return try self.answer.get() }
    }
    private func until(_ what: String, _ isTrue: () -> Bool) async {
        for _ in 0..<500 where !isTrue() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isTrue(), what)
    }

    func testItLooksAtTheStartAndEveryFewHoursOnlyWhileThatIsOn() async {
        XCTAssertEqual(AppUpdater.interval, 4 * 60 * 60)
        let updater = updater(automatic: true, interval: 0.05)
        XCTAssertEqual(updater.state.phase, .initializing)
        updater.settle(nil)
        await until("again and again") { asked.count > 2 }
        updater.set(automatic: false)
        await until("the last one has ended") { updater.state.canCheck }
        let before = asked.count
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(asked.count, before)
        // The command goes on, and a change of the channel looks only while it is automatic.
        updater.set(channel: .beta)
        XCTAssertEqual(asked.count, before)
        updater.check()
        await until("asked by hand") { asked.count == before + 1 && updater.state.phase == .current(later: nil) }
        XCTAssertEqual(asked.last, .beta)
    }

    func testACopyThatCannotBeUpdatedNeverAsksAndACheckBeforeThatIsKnownWaits() async {
        let refused = updater(automatic: true)
        refused.check()
        refused.settle(UpdateLocation.unwritable)
        refused.check()
        XCTAssertEqual(refused.state.phase, .unavailable(UpdateLocation.unwritable))
        XCTAssertFalse(refused.state.press("Check Now"))
        let updater = updater()
        updater.check()
        XCTAssertEqual(asked, [])
        updater.settle(nil)
        await until("it asks once") { asked == [.stable] }
    }

    func testOnlyAVerifiedUpdateIsInstalledAndOnlyAfterTheUserAskedAndTheBooksClosed() async {
        answer = .success(.update(release))
        let updater = updater()
        updater.settle(nil)
        updater.check()
        await until("ready") { updater.state.isReady }
        XCTAssertTrue(updater.state.hasNotice)
        updater.check()
        XCTAssertEqual(asked.count, 1, "nothing is looked for while one is ready")
        updater.restart()
        XCTAssertEqual([quits, installer.installed], [1, 0])
        XCTAssertTrue(updater.holdsQuit)
        // The user chose Cancel for a book that is not saved.
        updater.cancelRestart()
        XCTAssertFalse(updater.holdsQuit)
        updater.restart()
        await updater.finishQuit()
        XCTAssertEqual([quits, installer.installed], [2, 1])
    }

    /// AppKit does not quit while a sheet is open, and tells nobody.
    func testAQuitThatDidNotBeginCanBeAskedForAgainAndIsForgottenAfterwards() async {
        answer = .success(.update(release))
        let updater = updater()
        updater.settle(nil)
        updater.check()
        await until("ready") { updater.state.isReady }
        updater.restart()
        updater.restart()
        XCTAssertEqual(quits, 2, "the button is not dead")
        goesOn?()
        XCTAssertFalse(updater.isRestarting)
        XCTAssertTrue(updater.state.isReady)
        // An ordinary quit later does not open the app again.
        await updater.finishQuit()
        XCTAssertEqual(installer.installed, 0)
    }

    func testAnOrdinaryQuitDoesNotOpenTheAppAgainAndWaitsForAVerification() async {
        answer = .success(.update(release))
        installer.holds = true
        installer.problem = UpdateError.refused("another team")
        let updater = updater()
        updater.settle(nil)
        updater.check()
        await until("it is verified") { installer.isVerifying }
        XCTAssertTrue(updater.holdsQuit)
        var hasQuit = false
        let quitting = Task { await updater.finishQuit(); hasQuit = true }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(hasQuit)
        installer.hold?.resume()
        await quitting.value
        XCTAssertEqual(updater.state.phase, .failed(AppUpdater.refusal))
        XCTAssertEqual(installer.installed, 0)
    }

    func testAFailureCanBeTriedAgain() async {
        answer = .failure(UpdateError.feed("HTTP 503"))
        let updater = updater()
        updater.settle(nil)
        updater.check()
        await until("it says so") { updater.state.phase == .failed(AppUpdater.failure) }
        answer = .success(.needsSystem(version: "2.0.0", minimum: "17.0"))
        XCTAssertTrue(updater.state.canCheck)
        updater.check()
        await until("a version for another Mac") { if case .current(let later?) = updater.state.phase { later.contains("macOS 17.0") } else { false } }
        XCTAssertEqual(installer.prepared, [])
    }

    func testTheArchiveMustBeTheAppAndTheVersionThatWereChosen() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-archive-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let id = "ch.wirhabenzeit.imageflow.archive-test"
        func run(_ tool: String, _ arguments: String...) throws {
            let process = Process()
            (process.executableURL, process.arguments, process.standardError) = (URL(fileURLWithPath: tool), arguments, FileHandle.nullDevice)
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, tool)
        }
        /// Signed ad hoc, so what a Developer ID adds is not tried here but by its refusal.
        func archive(_ name: String, version: String = "1.2.0", build: String = "1.2.999", id: String = id, spoil: Bool = false) throws -> (UpdateRelease, URL) {
            let app = work.appendingPathComponent(name + "/Test.app"), contents = app.appendingPathComponent("Contents"), zip = work.appendingPathComponent(name + ".zip")
            try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: contents.appendingPathComponent("MacOS/Test").path)
            let info = ["CFBundleIdentifier": id, "CFBundleExecutable": "Test", "CFBundleShortVersionString": version, "CFBundleVersion": build, "LSMinimumSystemVersion": "15.0", "CFBundlePackageType": "APPL"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
            try run("/usr/bin/codesign", "-fs", "-", app.path)
            if spoil { try PropertyListSerialization.data(fromPropertyList: info.merging(["Extra": "1"]) { $1 }, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist")) }
            try run("/usr/bin/ditto", "-c", "-k", "--keepParent", app.path, zip.path)
            var json = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/update-feed.json"))) as! [String: Any]
            json = (json["release"] as! [String: Any]).merging(["size": try Data(contentsOf: zip).count, "sha256": ArchiveCheck.sha256(zip)!]) { $1 }
            return (try UpdateRelease(json), zip)
        }
        func verify(_ made: (UpdateRelease, URL), team: String? = nil) throws { try ArchiveCheck(made.0, bundleID: id, team: team).verify([made.1], in: work.appendingPathComponent(UUID().uuidString)) }
        let good = try archive("good")
        XCTAssertNoThrow(try verify(good))
        for (what, attempt) in [
            "another version": { try verify(archive("version", version: "1.1.9")) }, "another build number": { try verify(archive("build", build: "1.2.998")) }, "another app": { try verify(archive("id", id: id + ".other")) },
            "changed after signing": { try verify(archive("spoilt", spoil: true)) }, "no Developer ID": { try verify(good, team: "TEAM123456") },
            "another archive": { try verify((good.0, archive("other", version: "1.2.1").1)) }, "a team that is no team": { try verify(good, team: "A\" or anchor apple") },
        ] as [String: () throws -> Void] {
            XCTAssertThrowsError(try attempt(), what) { guard case UpdateError.refused = $0 else { return XCTFail("\(what): \($0)") } }
        }
    }

    func testWhereTheAppCannotBeUpdated() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-place-" + UUID().uuidString, isDirectory: true).resolvingSymlinksInPath(), app = work.appendingPathComponent("Apps/ImageFlow.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer {
            chmod(app.deletingLastPathComponent().path, 0o755)
            try? FileManager.default.removeItem(at: work)
        }
        XCTAssertNil(UpdateLocation.problem(of: app, downloads: work.appendingPathComponent("Downloads")))
        XCTAssertEqual(UpdateLocation.problem(of: app, downloads: work.appendingPathComponent("Apps")), UpdateLocation.moveToApplications)
        XCTAssertEqual(UpdateLocation.problem(of: URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/1/d/ImageFlow.app"), downloads: nil), UpdateLocation.moveToApplications)
        chmod(app.deletingLastPathComponent().path, 0o555)
        XCTAssertEqual(UpdateLocation.problem(of: app, downloads: nil), UpdateLocation.unwritable)
        // This test is signed ad hoc, or as Xcode's own.
        XCTAssertNil(UpdateLocation.team())
    }
}
