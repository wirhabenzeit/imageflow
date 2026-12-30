import CoreGraphics
import ImageIO
import XCTest
@testable import ImageFlowBook
@testable import ImageFlowSync
@testable import ImageFlowSyncCloudKit
@testable import ImageFlowSyncConnection
@testable import ImageFlowSyncSchedule
@testable import ImageFlowSyncSetup

/// What the app chooses and shows of sync, without its windows.
final class SyncSetupTests: XCTestCase {
    // MARK: Settings

    func testSettingsKeepWhatTheyDoNotKnow() throws {
        let folder = try scratch(), settings = NativeSettings(userData: folder.appendingPathComponent("user data"))
        XCTAssertNil(settings.sync)
        XCTAssertFalse(settings.agentAccess)
        try settings.set(agentAccess: true)
        var file = try object(Data(contentsOf: settings.file)) as! [String: Any]
        file["later"] = ["a": 1]
        try JSONSerialization.data(withJSONObject: file).write(to: settings.file)
        for setting in [SyncSetting.iCloud, .folder(URL(fileURLWithPath: folder.path, isDirectory: true))] {
            try settings.set(sync: setting)
            XCTAssertEqual(settings.sync, setting)
        }
        try settings.note(folder, syncs: true)
        try settings.set(sync: nil)
        XCTAssertNil(settings.sync)
        XCTAssertTrue(settings.agentAccess)
        XCTAssertEqual(settings.syncedBooks.map(\.path), [folder.path])
        XCTAssertNotNil(try object(Data(contentsOf: settings.file))["later"])
        // A setting of a later version is none that this one can use.
        for text in [#"{"sync":{"kind":"webdav"}}"#, #"{"sync":{"kind":"folder","path":"relative"}}"#, #"{"sync":3}"#, "{"] {
            try Data(text.utf8).write(to: settings.file)
            XCTAssertNil(settings.sync, text)
        }
    }

    /// A choice in Settings is written with all others: what cannot be read is not lost with it.
    func testADamagedFileIsKeptAndOneThatCannotBeReadIsNotWrittenOver() throws {
        final class Problems: @unchecked Sendable { var all: [String] = [] }
        let folder = try scratch(), problems = Problems(), settings = NativeSettings(userData: folder) { problems.all.append($0) }
        for (number, damaged) in [#"{"agentAccess":true,"sync":{"kind":"icl"#, "[1]", ""].enumerated() {
            try Data(damaged.utf8).write(to: settings.file)
            try settings.set(keepOriginals: false)
            XCTAssertFalse(settings.keepOriginals)
            let kept = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("preferences.damaged-") }
            XCTAssertEqual(kept.count, number + 1)
            XCTAssertTrue(try kept.contains { try Data(contentsOf: $0) == Data(damaged.utf8) }, damaged)
            XCTAssertEqual(problems.all.count, number + 1)
            XCTAssertTrue(kept.contains { problems.all[number].contains($0.lastPathComponent) })
            // Its name has the time, in milliseconds.
            usleep(2000)
        }
        try settings.set(sync: .iCloud)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: settings.file.path)
        XCTAssertThrowsError(try settings.set(agentAccess: true))
        XCTAssertEqual(problems.all.count, 4)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settings.file.path)
        XCTAssertEqual(settings.sync, .iCloud)
        XCTAssertFalse(settings.agentAccess)
    }

    func testAFolderInsideABookIsRefused() throws {
        let work = try scratch(), book = work.appendingPathComponent("Book"), inside = book.appendingPathComponent("files/remote"), remote = work.appendingPathComponent("remote")
        for folder in [inside, remote, work.appendingPathComponent("Other.imageflow/x")] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for name in ["project.json", "photos.json"] { try Data("{}".utf8).write(to: book.appendingPathComponent(name)) }
        XCTAssertEqual(try SyncSetting.choosing(remote), .folder(URL(fileURLWithPath: remote.path, isDirectory: true)))
        for folder in [inside, book, work.appendingPathComponent("Other.imageflow/x"), work.appendingPathComponent("none")] {
            XCTAssertThrowsError(try SyncSetting.choosing(folder), folder.path) { XCTAssertTrue($0 is SyncSetting.Refusal) }
        }
    }

    // MARK: The storage

    private struct NoEntitlement: Error {}

    func testRetriesDoNotPileUpBehindASlowOne() {
        var attempts = ConnectionAttempts()
        XCTAssertTrue(attempts.mayBegin())
        attempts.began()
        for _ in 0..<5 { XCTAssertFalse(attempts.mayBegin()) }
        // Another storage was chosen meanwhile.
        attempts.began()
        XCTAssertFalse(attempts.ended())
        XCTAssertTrue(attempts.ended(), "once for all that asked")
        XCTAssertTrue(attempts.mayBegin())
        attempts.began()
        XCTAssertFalse(attempts.ended(), "nobody asked")
    }

    /// The log says when the database is not the one that the user's books are in.
    func testTheLogNamesTheDevelopmentDatabase() {
        XCTAssertEqual(["Production", "Development", nil].map(SyncConnection.iCloudName), ["iCloud", "iCloud, Development environment", "iCloud"])
    }

    /// A folder whose disk is away is no empty remote: nothing is made in its place.
    func testAFolderThatIsAwayIsNotMadeAnew() async throws {
        let folder = try scratch().appendingPathComponent("remote"), connection = await SyncConnection.to(.folder(folder))
        guard case .ready(let remote, nil) = connection.storage else { return XCTFail("no storage") }
        await assertThrows(.unavailable) { try await remote.identity() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let identity = try await remote.identity()
        try FileManager.default.moveItem(at: folder, to: folder.appendingPathExtension("away"))
        await assertThrows(.unavailable) { try await remote.identity() }
        await assertThrows(.unavailable) { try await FolderStore(root: folder, isExpected: true).list("books/") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        try FileManager.default.moveItem(at: folder.appendingPathExtension("away"), to: folder)
        let again = try await remote.identity()
        XCTAssertEqual(again, identity)
    }

    func testICloudIsAskedWhoseItIs() async throws {
        let fake = FakeCloudKit()
        var options = CloudKitSyncStore.Options()
        options.backoff = { _ in 0 }
        let store = CloudKitSyncStore(fake, options: options)
        await fake.configure { $0.status = .noAccount }
        let signedOut = await SyncConnection.to(.iCloud) { store }
        guard case .none = signedOut.storage else { return XCTFail("nobody is signed in") }
        XCTAssertTrue(signedOut.isToRetry)
        XCTAssertTrue(signedOut.cloud === store, "its changes of the account are heard")

        await fake.configure { $0.status = .available }
        let one = await SyncConnection.to(.iCloud, before: signedOut) { throw NoEntitlement() }
        guard case .ready(let remote, let account?) = one.storage else { return XCTFail("no storage") }
        // The same account is no reason to begin anew.
        let same = await SyncConnection.to(.iCloud, before: one) { throw NoEntitlement() }
        guard case .ready(let still, account) = same.storage else { return XCTFail("no storage") }
        XCTAssertTrue(still === remote)
        await fake.signIn("_user-two")
        let two = await SyncConnection.to(.iCloud, before: one) { throw NoEntitlement() }
        guard case .ready(let other, let another?) = two.storage else { return XCTFail("no storage") }
        XCTAssertNotEqual(another, account)
        XCTAssertFalse(other === remote)
    }

    // MARK: What is shown

    private func words(_ state: BookSyncState, syncs: Bool = true, _ change: (inout BookSyncStatus) -> Void = { _ in }) -> SyncWords? {
        var status = BookSyncStatus(state)
        change(&status)
        return SyncWords(status, syncs: syncs, place: "Shared") { _ in "12:30" }
    }

    func testABookThatAnotherMacConvertedAsksWhenItIsClicked() {
        let shown = words(.convertedElsewhere)
        XCTAssertEqual(shown?.label, "Converted on another Mac")
        XCTAssertEqual(shown?.click, .conversion)
    }

    // MARK: The cover

    /// A field that only has the focus stops holding versions back; one with something typed in it does not until it is left.
    func testAFieldHoldsBackVersions() {
        var field = FieldHold()
        XCTAssertFalse(field.holds(at: 0))
        XCTAssertNil(field.end)
        field.began(with: "Coast", at: 100)
        XCTAssertEqual(field.end, 110)
        XCTAssertEqual([100, 109, 110].map { field.holds(at: $0) }, [true, true, false])
        field.typed("Coasts", at: 200)
        XCTAssertNil(field.end)
        XCTAssertTrue(field.holds(at: 100_000))
        // Taken back by hand.
        field.typed("Coast", at: 300)
        XCTAssertEqual([309, 310].map { field.holds(at: $0) }, [true, false])
        field.typed("", at: 400)
        field.ended()
        XCTAssertFalse(field.holds(at: 400))
    }
}
