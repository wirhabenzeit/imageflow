import os
import XCTest
@testable import ImageFlowSyncSetup

/// The settings are kept in memory while their file stays the same: that nobody can tell, whoever writes it.
final class NativeSettingsCachingTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("preferences.json") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-settings-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

    func testAFileThatStaysTheSameIsReadOnce() throws {
        let settings = NativeSettings(userData: folder)
        try Data(#"{"later":{"a":1}}"#.utf8).write(to: file)
        // What JSONSerialization made is the same object again only if the file was not parsed again.
        let first = try XCTUnwrap(settings.read()["later"]) as AnyObject, second = try XCTUnwrap(settings.read()["later"]) as AnyObject
        XCTAssertTrue(first === second)
        // Also for other settings of the same file.
        XCTAssertTrue(try XCTUnwrap(NativeSettings(userData: folder).read()["later"]) as AnyObject === first)
        try settings.set(agentAccess: true)
        XCTAssertFalse(try XCTUnwrap(settings.read()["later"]) as AnyObject === first)
    }

    func testWhatSomethingElseWritesIsSeenAtOnce() throws {
        let settings = NativeSettings(userData: folder), files = FileManager.default
        XCTAssertFalse(settings.agentAccess)
        // Of the same length, in place and as another file, right after it was read.
        for round in 0..<200 {
            let isOn = round % 2 == 0
            try Data(#"{"agentAccess":\#(isOn ? "true " : "false")}"#.utf8).write(to: file, options: round % 4 < 2 ? .atomic : [])
            XCTAssertEqual(settings.agentAccess, isOn, "round \(round)")
        }
        // With the date and the length it had.
        try Data(#"{"agentAccess":true }"#.utf8).write(to: file)
        let date = try XCTUnwrap(files.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        XCTAssertTrue(settings.agentAccess)
        try Data(#"{"agentAccess":false}"#.utf8).write(to: file)
        try files.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        XCTAssertFalse(settings.agentAccess)
        // Gone, and there again.
        try Data(#"{"agentAccess":true}"#.utf8).write(to: file)
        XCTAssertTrue(settings.agentAccess)
        try files.removeItem(at: file)
        XCTAssertFalse(settings.agentAccess)
        XCTAssertTrue(settings.read().isEmpty)
        // A link: what it leads to counts.
        let elsewhere = folder.appendingPathComponent("elsewhere.json")
        try Data(#"{"agentAccess":true}"#.utf8).write(to: elsewhere)
        try files.createSymbolicLink(at: file, withDestinationURL: elsewhere)
        XCTAssertTrue(settings.agentAccess)
        try Data(#"{"agentAccess":false}"#.utf8).write(to: elsewhere)
        XCTAssertFalse(settings.agentAccess)
    }

    func testAChangeKeepsWhatSomethingElseWroteSinceTheLastRead() throws {
        let settings = NativeSettings(userData: folder)
        try settings.set(agentAccess: true)
        XCTAssertTrue(settings.agentAccess)
        try Data(#"{"agentAccess":false,"later":[1]}"#.utf8).write(to: file)
        try settings.set(keepOriginals: false)
        XCTAssertFalse(settings.agentAccess)
        XCTAssertFalse(settings.keepOriginals)
        XCTAssertEqual(settings.read()["later"] as? [Int], [1])
    }

    /// The app has several `NativeSettings` of one file: none loses what another one wrote.
    func testChangesAtOnceLoseNothing() throws {
        let folder = try XCTUnwrap(folder), count = 60, failures = OSAllocatedUnfairLock<[String]>(initialState: [])
        let books = (0..<count).map { URL(fileURLWithPath: "/books/\($0)", isDirectory: true) }
        try NativeSettings(userData: folder).set(agentAccess: true)
        DispatchQueue.concurrentPerform(iterations: count * 3) { index in
            let settings = NativeSettings(userData: folder)
            do {
                switch index % 3 {
                case 0: try settings.note(books[index / 3], syncs: true)
                case 1: try settings.update { $0["key \(index / 3)"] = index / 3 }
                default: break
                }
            } catch { failures.withLock { $0.append("\(error)") } }
            // Never half of a file, nor one that is not there yet.
            if !settings.agentAccess { failures.withLock { $0.append("read nothing at \(index)") } }
        }
        XCTAssertEqual(failures.withLock { $0 }, [])
        let settings = NativeSettings(userData: folder), values = settings.read()
        XCTAssertEqual(Set(settings.syncedBooks.map(\.path)), Set(books.map(\.path)))
        for index in 0..<count { XCTAssertEqual(values["key \(index)"] as? Int, index) }
        XCTAssertEqual(try names(), ["preferences.json"])
    }

    func testTheStorageAndThoseBeforeItChangeTogether() throws {
        let settings = NativeSettings(userData: folder), folders = (0..<7).map { SyncSetting.folder(URL(fileURLWithPath: "/storage/\($0)", isDirectory: true)) }
        for setting in folders { try settings.set(sync: setting) }
        XCTAssertEqual(settings.sync, folders[6])
        XCTAssertEqual(settings.formerSync, [5, 4, 3, 2, 1].map { folders[$0] })
        try settings.set(sync: folders[3])
        XCTAssertEqual(settings.formerSync, [6, 5, 4, 3, 2].map { folders[$0] })
        try settings.set(sync: nil)
        XCTAssertNil(settings.sync)
        XCTAssertEqual(settings.formerSync.first, folders[3])
    }

    func testADamagedFileIsNotRememberedAsWhatItWas() throws {
        let problems = OSAllocatedUnfairLock<[String]>(initialState: []), folder = try XCTUnwrap(folder)
        // Whoever is told may look at the settings.
        let settings = NativeSettings(userData: folder) { problem in
            _ = NativeSettings(userData: folder).agentAccess
            problems.withLock { $0.append(problem) }
        }
        try settings.set(agentAccess: true)
        XCTAssertTrue(settings.agentAccess)
        let damaged = Data(#"{"agentAccess":true,"#.utf8)
        try damaged.write(to: file)
        XCTAssertFalse(settings.agentAccess)
        XCTAssertEqual(try Data(contentsOf: file), damaged, "reading changes nothing")
        // Mended by hand.
        try Data(#"{"agentAccess":true}"#.utf8).write(to: file)
        XCTAssertTrue(settings.agentAccess)

        try damaged.write(to: file)
        try settings.set(keepOriginals: false)
        XCTAssertFalse(settings.agentAccess)
        XCTAssertFalse(settings.keepOriginals)
        let kept = try XCTUnwrap(names().first { $0.hasPrefix("preferences.damaged-") })
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(kept)), damaged)
        XCTAssertEqual(problems.withLock { $0.count }, 1)
    }

    func testAFileThatCanNoLongerBeReadIsNotReadFromMemory() throws {
        let problems = OSAllocatedUnfairLock<[String]>(initialState: []), settings = NativeSettings(userData: folder) { problem in problems.withLock { $0.append(problem) } }
        try settings.set(agentAccess: true)
        XCTAssertTrue(settings.agentAccess)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        XCTAssertFalse(settings.agentAccess)
        XCTAssertThrowsError(try settings.set(keepOriginals: false)) { XCTAssertTrue($0 is NativeSettings.Unreadable) }
        XCTAssertEqual(problems.withLock { $0.count }, 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        XCTAssertTrue(settings.agentAccess)
        XCTAssertTrue(settings.keepOriginals)
    }
}
