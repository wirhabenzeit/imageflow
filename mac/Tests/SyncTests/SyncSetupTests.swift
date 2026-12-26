import CoreGraphics
import ImageIO
import XCTest
@testable import ImageFlowBook
@testable import ImageFlowSync
@testable import ImageFlowSyncCloudKit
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
            let kept = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("native-settings.damaged-") }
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

    func testTheBooksThatSyncAreRemembered() throws {
        let settings = NativeSettings(userData: try scratch())
        func book(_ name: String) -> URL { URL(fileURLWithPath: "/books/\(name).imageflow", isDirectory: true) }
        var names: [String] { settings.syncedBooks.map { $0.deletingPathExtension().lastPathComponent } }
        try settings.note(book("a"), syncs: true)
        try settings.note(book("b"), syncs: true)
        try settings.note(book("a"), syncs: true)
        XCTAssertEqual(names, ["b", "a"])
        try settings.note(book("moved"), syncs: true, was: book("a"))
        XCTAssertEqual(names, ["moved", "b"])
        try settings.note(book("moved"), syncs: true, was: book("moved"))
        XCTAssertEqual(names, ["moved", "b"])
        try settings.note(book("b"), syncs: false)
        XCTAssertEqual(names, ["moved"])
        for number in 0..<120 { try settings.note(book("\(number)"), syncs: true) }
        XCTAssertEqual(names.count, 100)
        XCTAssertEqual(names.first, "119")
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

    func testNoStorage() async throws {
        let off = await SyncConnection.to(nil), without = await SyncConnection.to(.iCloud) { throw NoEntitlement() }
        for (connection, reason) in [(off, SyncConnection.notSetUp), (without, SyncConnection.noICloud)] {
            guard case .none(reason) = connection.storage else { return XCTFail(reason) }
            XCTAssertFalse(connection.isToRetry)
        }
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

    func testABookThatDoesNotSyncShowsNothing() {
        XCTAssertNil(words(.off(.neverStarted)))
        XCTAssertNil(words(.off(.stopped)))
        XCTAssertNil(words(.unavailable(reason: "No iCloud."), syncs: false))
        XCTAssertNil(SyncWords(BookSyncStatus(.inSync), syncs: true, place: nil), "sync is off")
        XCTAssertEqual(words(.unavailable(reason: "No iCloud."))?.label, "Sync unavailable")
    }

    func testWhatEachStateSays() throws {
        let quiet = try XCTUnwrap(words(.inSync) { $0.lastSynced = Date() })
        XCTAssertEqual([quiet.label, quiet.detail], ["In sync", "This book matches its synced version.\nLast synced at 12:30.\nClick to sync with Shared."])
        XCTAssertEqual(quiet.tone, .quiet)
        XCTAssertEqual(words(.inSync) { $0.hasEdits = true }?.label, "Changes to sync")
        let busy = try XCTUnwrap(words(.deleted(at: nil)) { $0.isSyncing = true })
        XCTAssertEqual([busy.label, busy.detail], ["Syncing…", "Syncing with Shared."])
        XCTAssertTrue(busy.isBusy)
        XCTAssertEqual(busy.click, .none)
        let failed = try XCTUnwrap(words(.failed("The disk is away.")) { $0.retriesAt = Date() })
        XCTAssertEqual(failed.detail, "The disk is away.\nImageFlow tries again at 12:30.\nClick to sync with Shared.")
        let needing: [(BookSyncState, String, SyncWords.Click)] = [
            (.deleted(at: nil), "Removed from sync", .deleted), (.needsUpdate, "Update to sync", .sync), (.signInNeeded, "Sign-in needed", .settings), (.storageFull, "Sync storage full", .sync),
            (.templateMissing, "Sync stopped", .template), (.question(BookQuestion(kind: .unseen, id: "a")), "Which book is this?", .question),
            (.off(.otherRemote), "Synced elsewhere", .elsewhere), (.off(.otherAccount), "Another account", .elsewhere),
        ]
        for (state, label, click) in needing {
            let words = try XCTUnwrap(words(state))
            XCTAssertEqual(words.label, label)
            XCTAssertEqual(words.click, click, label)
            XCTAssertEqual(words.tone, .attention, label)
        }
    }

    func testOriginalsAreCounted() throws {
        let sending = try XCTUnwrap(words(.inSync) { ($0.originalsLeft, $0.sending) = (3, SyncProgress(done: 1, total: 4)) })
        XCTAssertEqual(sending.transfer, .init(text: "Uploading originals", done: 1, total: 4))
        XCTAssertTrue(sending.detail.contains("3 originals are still uploading from this Mac."))
        let full = try XCTUnwrap(words(.inSync) { ($0.originalsLeft, $0.leftBecause, $0.originalsHaveNoRoom) = (1, "The sync folder is full.", true) })
        XCTAssertTrue(full.detail.contains("1 original not uploaded: The sync folder is full."))
        XCTAssertEqual(full.tone, .attention)
    }

    func testWhatTheMenuOffers() {
        func offers(_ state: BookSyncState, isSyncing: Bool = false) -> [Bool] {
            var status = BookSyncStatus(state)
            status.isSyncing = isSyncing
            let offers = SyncOffers(status)
            return [offers.syncNow, offers.downloadOriginals, offers.start, offers.stop]
        }
        XCTAssertEqual(offers(.off(.neverStarted)), [false, false, true, false])
        XCTAssertEqual(offers(.off(.stopped)), [false, false, true, false])
        XCTAssertEqual(offers(.inSync), [true, true, false, true])
        XCTAssertEqual(offers(.inSync, isSyncing: true), [false, false, false, true])
        for state in [BookSyncState.deleted(at: nil), .off(.otherRemote), .off(.otherAccount)] { XCTAssertEqual(offers(state), [false, false, true, false], "with a question") }
        XCTAssertEqual(offers(.unavailable(reason: "")), [false, false, false, false])
        XCTAssertEqual(SyncOffers(nil), SyncOffers(BookSyncStatus(.unavailable(reason: ""))))
    }

    // MARK: The cover

    func testTheCoverIsTheFrontOfTheSheet() throws {
        let sheet = try scratch().appendingPathComponent("sheet.png"), size = (width: 2400, height: 1200)
        let context = try XCTUnwrap(CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 1200, y: 0, width: 1200, height: 1200))
        let target = try XCTUnwrap(CGImageDestinationCreateWithURL(sheet as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(target))

        func measure(_ jpeg: Data) throws -> [Int] {
            let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil)), image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            return [image.width, image.height]
        }
        let front = try XCTUnwrap(CoverPicture.jpeg(of: sheet, rightHalf: true)), whole = try XCTUnwrap(CoverPicture.jpeg(of: sheet, rightHalf: false))
        XCTAssertTrue(SyncRemote.isCover(front))
        XCTAssertEqual(try measure(front), [320, 320])
        XCTAssertEqual(try measure(whole), [320, 160])
        let image = try XCTUnwrap(CGImageSourceCreateWithData(front as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        var pixel = [UInt8](repeating: 0, count: 4)
        let one = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        one.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertGreaterThan(pixel[2], 200)
        XCTAssertLessThan(pixel[0], 60)
        XCTAssertNil(CoverPicture.jpeg(of: sheet.appendingPathExtension("none"), rightHalf: false))
    }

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
