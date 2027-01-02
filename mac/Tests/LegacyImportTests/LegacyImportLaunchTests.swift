import ImageFlowLibrary
import ImageFlowSettings
import ImageFlowUI
import XCTest
@testable import ImageFlowLegacyImport

/// What the app does once at its start (`LegacyImport.atLaunch`), and the record of it. The books are in `LegacyImportBooksTests`, beside the fixtures of the store.
@MainActor
final class LegacyImportLaunchTests: XCTestCase {
    private var folder: URL!
    private var importer: LegacyImport { LegacyImport(userData: folder, settings: folder, books: folder.appendingPathComponent("books")) }
    private var record: ImportRecord { ImportRecord(books: folder.appendingPathComponent("books")) }
    private let recent = UUID().uuidString.lowercased()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-import-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try FileManager.default.removeItem(at: folder) }

    private func leaveElectron() throws {
        try Data(#"{"appearance":"dark","sync":{"kind":"icloud"},"updateChannel":"stable"}"#.utf8).write(to: folder.appendingPathComponent("settings.json"))
        try Data(#"[{"id":"\#(recent)","path":"/books/A.imageflow","title":"A","openedAt":"2026-05-06T07:08:09.123Z"}]"#.utf8).write(to: folder.appendingPathComponent("recent-documents.json"))
    }
    private func launch() -> (settings: NativeSettings, recents: RecentBooks, items: [LegacyImport.Item], lines: [String]) {
        let settings = NativeSettings(userData: folder), recents = RecentBooks(folder: folder)
        nonisolated(unsafe) var lines: [String] = []
        let items = importer.atLaunch(settings, recents, books: false) { lines.append($0) }
        return (settings, recents, items, lines)
    }

    func testTheSettingsAndTheRecentBooksAreImportedOnceEachWithARecordOfItsOwn() throws {
        try leaveElectron()
        let first = launch()
        XCTAssertEqual(first.settings.appearance, .dark)
        XCTAssertEqual(first.settings.sync, .iCloud)
        XCTAssertEqual(first.settings.updateChannel, .stable)
        XCTAssertEqual(first.recents.books.map(\.id), [recent])
        XCTAssertEqual(first.items.map(\.name), ["recents", "settings"])
        XCTAssertTrue(first.items.allSatisfy(\.isDone))
        XCTAssertEqual(first.lines.count, 2)
        // What is chosen here afterwards stays, whatever the other app's files say then.
        try first.settings.set(appearance: .light)
        first.recents.clear()
        try Data(#"{"appearance":"dark","agentAccess":true}"#.utf8).write(to: folder.appendingPathComponent("settings.json"))
        let second = launch()
        XCTAssertEqual(second.settings.appearance, .light)
        XCTAssertFalse(second.settings.agentAccess)
        XCTAssertEqual(second.recents.books, [])
        XCTAssertEqual(second.lines, [])
        // Also when this app's own files are lost: the record says that the import was done.
        try FileManager.default.removeItem(at: second.settings.file)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("recents.json"))
        let third = launch()
        XCTAssertEqual(third.settings.appearance, .system)
        XCTAssertEqual(third.recents.books, [])
    }

    /// In the user's own folder the preferences go on into the defaults. Cut off between the two, the next start finds the file and copies them, and imports nothing again.
    func testThePreferencesOfTheElectronAppReachTheDefaults() throws {
        try leaveElectron()
        let name = "ch.wirhabenzeit.imageflow.tests." + UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            defaults.synchronize()
            try? FileManager.default.removeItem(at: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/\(name).plist"))
        }
        // As if the app had been killed after the file was written.
        try ElectronSettings.takeOver(into: NativeSettings(userData: folder))
        XCTAssertNil(defaults.object(forKey: "appearance"))
        for _ in 0..<2 {
            let settings = NativeSettings(userData: folder, defaults: defaults)
            importer.importSettings(into: settings) { _ in }
            XCTAssertEqual([settings.appearance == .dark, settings.updateChannel == .stable, settings.sync == .iCloud], [true, true, true])
            XCTAssertEqual(defaults.string(forKey: "appearance"), "dark")
            XCTAssertEqual(importer.leftOver(books: false), ["recents"])
        }
        // And in one go, for another user of the Mac.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("preferences.json"))
        try FileManager.default.removeItem(at: record.folder)
        defaults.removePersistentDomain(forName: name)
        let settings = NativeSettings(userData: folder, defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "preferencesVersion"), "nothing was chosen yet")
        importer.importSettings(into: settings) { _ in }
        XCTAssertEqual(defaults.string(forKey: "appearance"), "dark")
        XCTAssertEqual(settings.sync, .iCloud)
    }

    /// Killed after the settings and before the recent books: the next start does the rest, and not the settings again.
    func testAStartThatIsCutOffBetweenTheTwoGoesOn() throws {
        try leaveElectron()
        let settings = NativeSettings(userData: folder)
        importer.importSettings(into: settings) { _ in }
        XCTAssertEqual(importer.items().map(\.name), ["settings"])
        try settings.set(appearance: .light)
        let next = launch()
        XCTAssertEqual(next.settings.appearance, .light)
        XCTAssertEqual(next.recents.books.map(\.id), [recent])
        XCTAssertEqual(next.lines.count, 1)
        XCTAssertEqual(importer.leftOver(), [])
    }

    /// A Mac that never had the Electron app gets no record. Its data may still come, as from a backup, and is imported then.
    func testWithoutTheElectronAppThereIsNoRecordAndItsDataMayComeLater() throws {
        XCTAssertEqual(launch().items, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.folder.path))
        try leaveElectron()
        let later = launch()
        XCTAssertEqual(later.settings.appearance, .dark)
        XCTAssertEqual(later.recents.books.map(\.id), [recent])
    }

    /// A backup with the Electron app's data and this app's own settings and list from an earlier day, without a record: an earlier build imported them, and they are kept.
    func testSettingsOfThisAppFromBeforeTheRecordAreKept() throws {
        try leaveElectron()
        try Data(#"{"appearance":"light"}"#.utf8).write(to: folder.appendingPathComponent("preferences.json"))
        try Data("[]".utf8).write(to: folder.appendingPathComponent("recents.json"))
        let found = launch()
        XCTAssertEqual(found.settings.appearance, .light)
        XCTAssertNil(found.settings.sync)
        XCTAssertEqual(found.recents.books, [])
        XCTAssertTrue(found.items.allSatisfy(\.isDone))
        XCTAssertEqual(found.items.count, 2)
    }

    /// A step that fails says so in the record, holds the import back as one that can be done now, and is tried again.
    func testAStepThatFailsIsNotedAndTriedAgain() throws {
        try leaveElectron()
        let blocked = folder.appendingPathComponent("blocked", isDirectory: true)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: folder.appendingPathComponent("settings.json"), to: blocked.appendingPathComponent("settings.json"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: blocked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path) }
        let here = LegacyImport(userData: blocked, settings: blocked, books: folder.appendingPathComponent("books"))
        here.importSettings(into: NativeSettings(userData: blocked) { _ in }) { _ in }
        let failed = here.items()
        XCTAssertEqual(failed.map(\.waiting), ["failed"])
        XCTAssertEqual(here.leftOver(), ["settings"])
        XCTAssertEqual(here.leftOver(retried: true), ["settings"], "what failed is tried again, and waited for")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path)
        let settings = NativeSettings(userData: blocked)
        here.importSettings(into: settings) { _ in }
        XCTAssertEqual(settings.appearance, .dark)
        XCTAssertEqual(here.leftOver(), [])
    }

    /// What a version without the import can still find out: that this Mac was never taken over, or not all of it (#810). It asks what is there, not only what was noted.
    func testWhatWasNeverTakenOverIsFoundWithoutImportingIt() throws {
        XCTAssertEqual(importer.leftOver(), [], "a Mac that never had the Electron app")
        try leaveElectron()
        let documents = folder.appendingPathComponent("document-state/16777234-77-6", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        XCTAssertEqual(importer.leftOver(books: false), ["settings", "recents"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.folder.path), "it only looks")
        _ = launch()
        XCTAssertEqual(importer.leftOver(books: false), [])
    }

    /// Where no record can be kept, nobody may say that it was done.
    func testAnImportWithoutARecordIsLeftOver() throws {
        try leaveElectron()
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("books"), withIntermediateDirectories: true)
        try Data().write(to: record.folder)
        _ = launch()
        XCTAssertEqual(importer.leftOver(books: false), ["settings", "recents"])
    }
}
