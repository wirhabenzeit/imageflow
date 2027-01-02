#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowAppSupport
import ImageFlowOpenBook
import ImageFlowSyncSchedule
import ImageFlowUI
import XCTest

/// What is put together at launch: a release takes nothing of what a check is given, and two sets of services in one process have nothing in common.
@MainActor
final class AppServicesAppTests: AppTestCase {
    /// All that checks and development set, each to something that would show.
    private func everything(_ place: URL) -> [String: String] {
        var all = ["IMAGEFLOW_TEST_CONTROL": "1", "IMAGEFLOW_VISIBLE": "1", "IMAGEFLOW_TEST_PROBE": "slow", "IMAGEFLOW_SYNC_POLL": "0.1", "IMAGEFLOW_PREVIEW_WIDTH": "300"]
        for name in ["PREVIEW_CACHE", "DRAFT_STORE", "USER_DATA", "TEST_HOME", "TEST_FOLDER", "FAKE_PHOTOS"] { all["IMAGEFLOW_" + name] = place.appendingPathComponent(name).path }
        return all
    }
    private func launch(_ place: URL) throws -> (DocumentLaunch, LaunchOptions) {
        let arguments = ["ImageFlow"] + ["user-data", "settings", "state", "copies", "work"].flatMap { ["--" + $0, place.appendingPathComponent($0).path] }
        return (try DocumentLaunch(arguments, isRelease: false), LaunchOptions(arguments, isRelease: false))
    }

    func testAReleaseTakesNothingThatACheckIsGiven() throws {
        let variables = everything(folder)
        let users = AppRun(isRelease: true, environment: variables.filter { $0.key != "IMAGEFLOW_TEST_CONTROL" }), asked = AppRun(isRelease: true, environment: variables), development = AppRun(isRelease: false, environment: variables)
        for run in [users, asked] {
            XCTAssertEqual(run.environment, [:])
            XCTAssertFalse(run.isCheck)
            for name in variables.keys {
                XCTAssertNil(run[name])
                XCTAssertNil(run.folder(name))
            }
        }
        // It is still told apart, so that it keeps off the user's folders and asks for no updates.
        XCTAssertTrue(users.isUsersApp)
        XCTAssertFalse(asked.isUsersApp)
        XCTAssertTrue(asked.isAsked)
        XCTAssertTrue(development.isCheck)
        XCTAssertFalse(development.isUsersApp)
        XCTAssertEqual(development.folder("IMAGEFLOW_DRAFT_STORE")?.path, variables["IMAGEFLOW_DRAFT_STORE"])
        XCTAssertNil(AppRun(isRelease: false, environment: ["IMAGEFLOW_DRAFT_STORE": ""])["IMAGEFLOW_DRAFT_STORE"])

        let (launch, options) = try launch(folder), services = AppServices.live(asked, launch: launch, options: options)
        XCTAssertNil(services.record)
        XCTAssertTrue(services.ports.isAttended)
        XCTAssertEqual(services.caches.root, AppCaches.ofUser.root)
        XCTAssertEqual(services.windows.previews.width, PreviewCache.fullWidth)
        XCTAssertNil(services.changesPages)
        XCTAssertNil(services.drafts, "It was given disposable copies, which share no drafts with the user's books")
        XCTAssertFalse(services.canSyncThroughFolder)
        XCTAssertFalse(services.isOfUser)
        XCTAssertFalse(services.windows.keepsWindows)
        XCTAssertNotEqual(services.syncTiming.poll, 0.1)
    }

    func testTwoChecksInOneProcessHaveNothingInCommon() async throws {
        let places = ["one", "two"].map { folder.appendingPathComponent($0, isDirectory: true) }
        let both = try places.map { place in
            let (launch, options) = try launch(place)
            var variables = everything(place)
            if place == places[1] { for name in ["IMAGEFLOW_VISIBLE", "IMAGEFLOW_TEST_PROBE", "IMAGEFLOW_SYNC_POLL", "IMAGEFLOW_PREVIEW_WIDTH"] { variables[name] = nil } }
            return AppServices.check(AppRun(isRelease: false, environment: variables), launch: launch, options: options)
        }
        let one = both[0], two = both[1], window = NSWindow()
        let (first, second) = (try XCTUnwrap(one.record), try XCTUnwrap(two.record))
        XCTAssertEqual(both.map { $0.windows.previews.width }, [300, PreviewCache.fullWidth])
        XCTAssertEqual(both.map { $0.changesPages != nil }, [true, false])
        XCTAssertEqual(both.map(\.syncTiming.poll), [0.1, SyncTiming().poll])
        XCTAssertEqual(both.map(\.caches.root.path), places.map { $0.appendingPathComponent("PREVIEW_CACHE").path })
        XCTAssertEqual(both.map(\.drafts?.path), places.map { $0.appendingPathComponent("DRAFT_STORE").path })

        // What is asked, handed on and copied.
        func chosen(_ services: AppServices) async -> URL? { await services.ports.place(.init(purpose: .unsavedCopy, name: "Copy"), on: window) }
        first.places[.unsavedCopy] = places[0]
        let (here, there) = (await chosen(one), await chosen(two))
        XCTAssertEqual(here, places[0])
        XCTAssertNil(there, "Nobody has chosen a place in this one")
        one.ports.open(URL(string: "https://example.com/one")!)
        two.ports.show(places[1])
        two.ports.copy("words")
        XCTAssertEqual(first.handed, ["https://example.com/one"])
        XCTAssertEqual(second.handed, [places[1].path])
        XCTAssertEqual([first.copied, second.copied], [[], ["words"]])
        // One test's own answers are not those of the other, nor of the app around it.
        var beeps = 0
        await one.ports.withOverrides({ $0.beep = { beeps += 1 } }) {
            for services in [one, two, self.services] { services.ports.beep() }
        }
        XCTAssertEqual(beeps, 1)

        // What the user has set in the windows, and the Trash.
        one.windows.preferences.set(["photo"], "sections")
        XCTAssertNil(two.windows.preferences.object("sections"))
        XCTAssertNil(preferences.object("sections"))
        let file = folder.appendingPathComponent("photo.jpg"), bin = folder.appendingPathComponent("bin", isDirectory: true)
        try Data("photo".utf8).write(to: file)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        first.trash.withLock { $0 = bin }
        XCTAssertThrowsError(try two.windows.trash(file))
        try one.windows.trash(file)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: bin.path), ["photo.jpg"])
    }
}
#endif
