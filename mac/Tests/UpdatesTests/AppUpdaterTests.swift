import CryptoKit
import ImageFlowSettings
import ImageFlowUI
import XCTest
@testable import ImageFlowUpdates

@MainActor
final class AppUpdaterTests: XCTestCase {
    /// Sparkle, as far as `AppUpdater` sees it. What Sparkle itself does is in mac/checks/upgrade.mjs.
    private final class Engine: UpdateEngine {
        var started: [Bool] = [], automatic: [Bool] = [], looks = 0, installed = 0, isVerifying = false
        var problem: (any Error)?, hold: CheckedContinuation<Void, Never>?
        weak var owner: AppUpdater?
        func start(automatic: Bool) throws { started.append(automatic); if let problem { throw problem } }
        func set(automatic: Bool) { self.automatic.append(automatic) }
        func look() async throws { looks += 1; if let problem { throw problem }; try owner?.began() }
        func verified() async { await withCheckedContinuation { hold = $0 }; isVerifying = false }
        func install() async { installed += 1 }
        /// One release from the feed to `ready`, or to the reason why not, as the engine goes through it.
        func find(_ version: String, carriesImport: Bool = false) {
            guard let owner else { return }
            do { try owner.began(); try owner.mayTake(version, carriesImport: carriesImport) } catch { return owner.ended(error) }
            owner.downloading(0.5)
            owner.ready(version)
        }
    }
    private var engine = Engine(), quits = 0, goesOn: (@MainActor () -> Void)?
    /// `imported`: whether the import has ended, and with nothing that failed; nil while it goes on.
    private func updater(automatic: Bool = false, imported: Bool? = true) -> AppUpdater {
        let state = UpdatesState()
        state.isAutomatic = automatic
        let updater = AppUpdater(state: state, engine: engine, quit: { self.quits += 1; self.goesOn = $0 })
        engine.owner = updater
        if let imported { updater.importEnded(isComplete: imported) }
        return updater
    }
    private func until(_ what: String, _ isTrue: () -> Bool) async {
        for _ in 0..<500 where !isTrue() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isTrue(), what)
    }

    func testTheEngineHasTheScheduleAndTheCommandGoesOnWithoutIt() async {
        let updater = updater(automatic: true)
        updater.settle(nil)
        XCTAssertEqual(engine.started, [true])
        XCTAssertEqual([engine.looks, updater.state.phase == .idle ? 1 : 0], [0, 1], "when to look first is the engine's to say")
        updater.set(automatic: false)
        updater.set(automatic: false)
        XCTAssertEqual(engine.automatic, [false])
        // A change of the channel looks only while it is automatic.
        updater.set(channel: .beta)
        updater.check()
        await until("asked by hand") { engine.looks == 1 }
        XCTAssertEqual(updater.state.phase, .checking)
        updater.check()
        updater.set(channel: .stable)
        XCTAssertEqual(updater.state.channel, .beta, "not while one is looked for")
        updater.ended(nil)
        XCTAssertEqual(updater.state.phase, .current(later: nil))
        updater.set(automatic: true)
        updater.set(channel: .stable)
        await until("the channel was changed") { engine.looks == 2 }
    }

    func testACopyThatCannotBeUpdatedNeverAsksAndACheckBeforeThatIsKnownWaits() async {
        let refused = updater(automatic: true)
        refused.check()
        refused.settle(UpdateLocation.unwritable)
        refused.check()
        refused.importEnded(isComplete: true)
        XCTAssertEqual(refused.state.phase, .unavailable(UpdateLocation.unwritable))
        XCTAssertFalse(refused.state.press("Check Now"))
        XCTAssertThrowsError(try refused.began())
        XCTAssertEqual(engine.started, [])
        let updater = updater()
        updater.check()
        XCTAssertEqual(engine.looks, 0)
        updater.settle(nil)
        await until("it asks once") { engine.looks == 1 }
    }

    func testNothingIsLookedForWhileTheImportRunsAndItSaysWhy() async {
        for first in ["the import", "the place"] {
            engine = Engine()
            let updater = updater(automatic: true, imported: nil)
            updater.settle(nil)
            XCTAssertEqual(updater.state.text, AppUpdater.importing)
            XCTAssertEqual(updater.state.commands, [], "nothing can be pressed")
            XCTAssertTrue(updater.state.canUpdate, "the choices can be made")
            updater.check()
            XCTAssertThrowsError(try updater.began())
            XCTAssertEqual([engine.started.count, engine.looks], [0, 0], first)
            updater.importEnded(isComplete: true)
            XCTAssertEqual(engine.started, [true])
            await until("what was asked for meanwhile") { engine.looks == 1 }
            engine.find("1.9.0")
            XCTAssertEqual(updater.state.phase, .ready(version: "1.9.0"))
        }
    }

    func testAfterAFailedImportOnlyAReleaseThatRepeatsItIsTaken() {
        let updater = updater(imported: false)
        updater.settle(nil)
        engine.find("1.9.0")
        XCTAssertEqual(updater.state.text, AppUpdater.unfinishedImport("1.9.0"))
        XCTAssertFalse(updater.state.isReady || updater.state.isProblem || updater.holdsQuit)
        XCTAssertTrue(updater.state.canCheck)
        // A fix that has to reach it.
        engine.find("1.2.7", carriesImport: true)
        XCTAssertEqual(updater.state.phase, .ready(version: "1.2.7"))
    }

    func testOnlyAVerifiedUpdateIsInstalledAndOnlyAfterTheUserAskedAndTheBooksClosed() async {
        let updater = updater()
        updater.settle(nil)
        engine.find("1.9.0")
        XCTAssertTrue(updater.state.hasNotice)
        updater.check()
        XCTAssertThrowsError(try updater.began(), "nothing is looked for while one is ready")
        XCTAssertEqual(engine.looks, 0)
        updater.restart()
        XCTAssertEqual([quits, engine.installed], [1, 0])
        XCTAssertTrue(updater.holdsQuit)
        // The user chose Cancel for a book that is not saved.
        updater.cancelRestart()
        XCTAssertFalse(updater.holdsQuit)
        updater.restart()
        await updater.finishQuit()
        XCTAssertEqual([quits, engine.installed], [2, 1])
        XCTAssertThrowsError(try updater.began(), "the app ends")
    }

    /// AppKit does not quit while a sheet is open, and tells nobody.
    func testAQuitThatDidNotBeginCanBeAskedForAgainAndIsForgottenAfterwards() async {
        let updater = updater()
        updater.settle(nil)
        engine.find("1.9.0")
        updater.restart()
        updater.restart()
        XCTAssertEqual(quits, 2, "the button is not dead")
        goesOn?()
        XCTAssertFalse(updater.isRestarting)
        XCTAssertTrue(updater.state.isReady)
        // An ordinary quit later does not open the app again.
        await updater.finishQuit()
        XCTAssertEqual(engine.installed, 0)
    }

    func testAnOrdinaryQuitDoesNotOpenTheAppAgainAndWaitsForAVerification() async {
        let updater = updater()
        updater.settle(nil)
        engine.isVerifying = true
        XCTAssertTrue(updater.holdsQuit)
        var hasQuit = false
        let quitting = Task { await updater.finishQuit(); hasQuit = true }
        await until("it waits") { engine.hold != nil }
        XCTAssertFalse(hasQuit)
        updater.ended(UpdateError.refused("another team"))
        engine.hold?.resume()
        await quitting.value
        XCTAssertEqual(updater.state.phase, .failed(AppUpdater.refusal))
        XCTAssertEqual(engine.installed, 0)
    }

    func testAFailureCanBeTriedAgain() async {
        let updater = updater()
        updater.settle(nil)
        engine.problem = UpdateError.feed("HTTP 503")
        updater.check()
        await until("it says so") { updater.state.phase == .failed(AppUpdater.failure) }
        XCTAssertTrue(updater.state.canCheck)
        updater.ended(UpdateError.withheld(AppUpdater.needsSystem("2.0.0", "17.0")))
        XCTAssertEqual(updater.state.text, "ImageFlow 2.0.0 needs macOS 17.0. You have the last version for this Mac.")
        // What was ready is gone.
        engine.find("1.9.0")
        updater.ended(nil)
        XCTAssertEqual(updater.state.phase, .failed(AppUpdater.failure))
        // Sparkle finds the app set up wrongly.
        engine = Engine()
        engine.problem = UpdateError.feed("no key")
        let broken = self.updater()
        broken.settle(nil)
        XCTAssertEqual(broken.state.phase, .unavailable(AppUpdater.failure))
    }

    /// The real feed is asked only by the app that users have, over TLS.
    func testEachChannelHasItsFeedAndNoTestOrDevelopmentBuildAsksTheRealOne() {
        let base = URL(string: "https://imageflow.uk/updates/native")!
        XCTAssertEqual(UpdateChannel.allCases.map { Appcast.address(base, $0).absoluteString }, ["stable", "beta"].map { "https://imageflow.uk/updates/native/\($0)/darwin-arm64/appcast.xml" })
        XCTAssertEqual(UpdateChannel.allCases.map(Appcast.allowed), [[], ["beta"]])
        for address in ["https://imageflow.uk/updates/native/stable/darwin-arm64/appcast.xml", "https://IMAGEFLOW.uk/updates", "https://www.imageflow.uk/", "https://wirhabenzeit.github.io/imageflow/updates"] {
            let url = URL(string: address)!
            XCTAssertFalse(Appcast.mayRequest(url, isUsersApp: false), address)
            XCTAssertTrue(Appcast.mayRequest(url, isUsersApp: true), address)
        }
        XCTAssertFalse(Appcast.mayRequest(URL(string: "http://imageflow.uk/updates")!, isUsersApp: true))
        // A server on this Mac is for checks only.
        XCTAssertTrue(Appcast.mayRequest(URL(string: "http://127.0.0.1:8000/updates")!, isUsersApp: false))
        XCTAssertFalse(Appcast.mayRequest(URL(string: "http://127.0.0.1:8000/updates")!, isUsersApp: true))
        XCTAssertFalse(Appcast.mayRequest(URL(string: "http://example.com/updates")!, isUsersApp: false))
        for (version, channel) in ["1.2.0": .stable, "1.2.0-beta.12": .beta, "1.2.0-test.1": nil, "1.2.0-beta": nil, "1.2": nil, "": nil] as [String: UpdateChannel?] { XCTAssertEqual(UpdateChannel(ofVersion: version), channel, version) }
    }

    func testTheArchiveMustBeTheAppAndTheVersionThatWereChosen() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-archive-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let id = "ch.wirhabenzeit.imageflow.archive-test", key = Curve25519.Signing.PrivateKey()
        func run(_ tool: String, _ arguments: String...) throws {
            let process = Process()
            (process.executableURL, process.arguments, process.standardError) = (URL(fileURLWithPath: tool), arguments, FileHandle.nullDevice)
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, tool)
        }
        /// Signed ad hoc, so what a Developer ID adds is not tried here but by its refusal.
        func archive(_ name: String, version: String = "1.2.0", build: String = "1.2.999", id: String = id, spoil: Bool = false) throws -> (ArchiveCheck.Release, URL) {
            let app = work.appendingPathComponent(name + "/Test.app"), contents = app.appendingPathComponent("Contents"), zip = work.appendingPathComponent(name + ".zip")
            try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: contents.appendingPathComponent("MacOS/Test").path)
            let info = ["CFBundleIdentifier": id, "CFBundleExecutable": "Test", "CFBundleShortVersionString": version, "CFBundleVersion": build, "LSMinimumSystemVersion": "15.0", "CFBundlePackageType": "APPL"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
            try run("/usr/bin/codesign", "-fs", "-", app.path)
            if spoil { try PropertyListSerialization.data(fromPropertyList: info.merging(["Extra": "1"]) { $1 }, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist")) }
            try run("/usr/bin/ditto", "-c", "-k", "--keepParent", app.path, zip.path)
            let bytes = try Data(contentsOf: zip)
            return (.init(version: "1.2.0", build: "1.2.999", minimumSystemVersion: "15.0", size: UInt64(bytes.count), edSignature: try key.signature(for: bytes).base64EncodedString()), zip)
        }
        func verify(_ made: (ArchiveCheck.Release, URL), team: String? = nil) throws { try ArchiveCheck(made.0, publicKey: key.publicKey.rawRepresentation.base64EncodedString(), bundleID: id, team: team).verify([made.1], in: work.appendingPathComponent(UUID().uuidString)) }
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
