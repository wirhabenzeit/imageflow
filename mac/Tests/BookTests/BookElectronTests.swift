import CryptoKit
import XCTest
@testable import ImageFlowBook

/// What ImageFlow 1.0 left on this Mac, and 1.0 while it still runs.
final class BookElectronTests: BookTestCase {
    private let line = "{\"version\":1,\"checkpoint\":\"one\"}\n"
    private static let remote = "\"remoteId\":\"r\""
    private static func synced(_ id: String?) -> String { "\"lastSynced\":{\"commitId\":\"c\"" + (id.map { ",\"bookId\":\"\($0)\"" } ?? "") + "}" }

    /// History, a sync record with its companions, approvals, the index of previews, and what is not taken over.
    @discardableResult
    private func leaveState(_ folder: URL, sync: String...) throws -> URL {
        let state = try electronFolder(folder), key = try FolderIdentity.electronKey(of: folder.path)
        for name in ["history", "sync/staged"] { try FileManager.default.createDirectory(at: state.appendingPathComponent(name), withIntermediateDirectories: true) }
        try write(line, state, "history/ledger.jsonl")
        try write("{\(([" \"version\":1"] + sync).joined(separator: ", "))}\n", state, "sync/sync.json")
        try write("{\"version\":1,\"record\":\"digest\"}\n", state, "sync/sync-marks.json")
        try write("{\"version\":1}\n", state, "sync/sync-cover.json")
        try write("x", state, "sync/staged/blob")
        try write("{}", state, "writer.lock")
        for (place, text) in [(locations.electronApprovals!, "{\"photo:one\":{\"path\":\"/x/one.jpg\"},\"trust:book\":{\"path\":\"trusted\"}}"),
                              (locations.electronSources!, "{\"photo:one\":{\"snapshot\":\"s\"}}")] {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try write(text, place, key + ".json")
        }
        return state
    }

    private static let taken = ["history/ledger.jsonl", "sync/sync.json", "sync/sync-marks.json", "sync/sync-cover.json"]

    // MARK: - Taking over

    func testStateIsTakenOver() async throws {
        let folder = try makeBook()
        let old = try leaveState(folder, sync: Self.remote, Self.synced(Self.id))
        let key = try FolderIdentity.electronKey(of: folder.path)
        let (before, access) = (try contents(old), try contents(locations.electronApprovals!))
        for round in 1...2 {
            let visit = try await visit(folder)
            XCTAssertNil(visit.question)
            XCTAssertEqual(visit.id, Self.id)
            let state = try stateFolder()
            for name in Self.taken where round == 1 || name != Self.taken[0] { XCTAssertEqual(text(state, name), text(old, name), name) }
            XCTAssertEqual(try contents(state).keys.sorted(), (Self.taken + ["approvals.json", "sources.json", "home.json", "writer.lock"]).sorted())
            XCTAssertEqual(text(state, "approvals.json"), text(locations.electronApprovals!, key + ".json"))
            XCTAssertEqual(text(state, "sources.json"), text(locations.electronSources!, key + ".json"))
            // The second opening does not bring the old state back over the new.
            try write(line + line, state, Self.taken[0])
        }
        XCTAssertEqual(text(try stateFolder(), Self.taken[0]), line + line)
        XCTAssertEqual(try contents(old), before, "1.0's folder was changed")
        XCTAssertEqual(try contents(locations.electronApprovals!), access)
        let session = try await open(folder)
        let view = await session.formerViewKey
        XCTAssertEqual(view, BookFiles.digest(Data(key.utf8)))
        await session.close()
    }

    /// What was changed since does not come back from 1.0 when the state here is lost, or the book gets another id.
    func testStateIsTakenOverOnlyOnce() async throws {
        for damage in ["home", "id"] {
            let folder = try makeBook(damage + ".imageflow")
            try leaveState(folder, sync: Self.remote, Self.synced(Self.id))
            try await visit(folder)
            try write("{}", try stateFolder(), "approvals.json")
            if damage == "home" { try write("damaged", try stateFolder(), "home.json") } else {
                Self.id = BookFiles.newName()
                try write(Self.project("Another"), folder, "project.json")
            }
            let session = try await open(folder)
            let (approvals, question) = (await session.approvals, await session.question)
            XCTAssertNil(approvals, damage)
            XCTAssertEqual(question?.kind, damage == "home" ? .restored(unfinishedSave: false) : .otherID)
            XCTAssertNil(text(try stateFolder(), "sync/sync.json"))
            await session.close()
            try? FileManager.default.removeItem(at: locations.books.appendingPathComponent(Self.id))
            let reader = try await open(folder, access: .readOnly)
            let read = await reader.approvals
            XCTAssertNotEqual(read.map { String(decoding: $0, as: UTF8.self).contains("trust:book") }, true)
            await reader.close()
        }
        // Killed between the state and the note that it was taken: made up for with the next opening.
        let folder = try makeBook()
        try leaveState(folder, sync: Self.remote)
        try await visit(folder)
        try FileManager.default.removeItem(at: locations.books.appendingPathComponent("taken-over"))
        try await visit(folder)
        XCTAssertTrue(try ElectronState(folder.path, locations).isTaken)
    }

    /// Stopped anywhere, the next opening ends the same way: one state folder, complete.
    func testTakingOverCanBeInterruptedAnywhere() async throws {
        enum Kind: CaseIterable { case same, noID, copy }
        for kind in Kind.allCases {
            var stops = 0
            for stop in 0... {
                try? FileManager.default.removeItem(at: locations.books)
                let folder = try makeBook("\(kind)-\(stop).imageflow")
                let first = Self.id
                var book = folder
                if kind == .noID { try write(Self.project("Before", id: nil), folder, "project.json") }
                if kind == .copy {
                    try await visit(folder)
                    book = try copy(folder, "\(kind)-\(stop)-copy.imageflow")
                }
                if kind == .noID { try leaveState(book, sync: Self.remote) } else { try leaveState(book, sync: Self.remote, Self.synced(first)) }
                let before = try contents(book)
                let count = Box(0)
                var stopped = false
                do {
                    // Made in here: it goes with the interruption, as in `BookSession.open` and as with the process. While it lives it holds the
                    // lock across the apps, and the book is rightly refused.
                    var claim = BookClaim(book.path, locations) { _ in
                        defer { count.value += 1 }
                        if count.value == stop { throw Injected() }
                    }
                    _ = try claim.settle()
                } catch is Injected { stopped = true }
                let id = try await visit(book).id, state = try stateFolder(id)
                XCTAssertEqual(id == first, kind == .same, "\(kind) \(stop)")
                XCTAssertEqual(text(state, "history/ledger.jsonl"), line)
                XCTAssertNotNil(text(state, "approvals.json"))
                XCTAssertEqual(text(state, "sync/sync.json") != nil, kind != .copy, "a copy does not go on with the sync of the original")
                XCTAssertEqual(try home(id)?.folder, try FolderIdentity(book.path))
                XCTAssertEqual(try names(), kind == .copy ? [first, id].sorted() : [id], "\(kind) \(stop)")
                XCTAssertEqual(try contents(book), before)
                if !stopped { stops = stop; break }
            }
            XCTAssertEqual(stops, 2)
        }
    }

    /// Releases before ADR 0010 kept the history inside the book.
    func testHistoryInsideTheBookIsTakenOver() async throws {
        let folder = try makeBook()
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".imageflow/history"), withIntermediateDirectories: true)
        try write(line, folder, ".imageflow/history/ledger.jsonl")
        try await visit(folder)
        XCTAssertEqual(text(try stateFolder(), "history/ledger.jsonl"), line)
    }

    /// Before the volume's UUID, Electron used the device number, which changes with a restart. Entries that contradict
    /// each other allow nothing.
    func testOlderApprovalsAreMerged() async throws {
        let folder = try makeBook()
        guard FolderIdentity.volume(folder.path) != nil else { throw XCTSkip("a volume without a UUID") }
        let access = try XCTUnwrap(locations.electronApprovals), identity = try FolderIdentity(folder.path)
        try FileManager.default.createDirectory(at: access, withIntermediateDirectories: true)
        let end = "-\(identity.inode)-\(identity.birth).json"
        try write("{\"photo:a\":{\"path\":\"/a\"},\"photo:b\":{\"path\":\"/b\"}}", access, "16777234" + end)
        try write("{\"photo:b\":{\"path\":\"/other\"},\"photo:c\":{\"path\":\"/c\"}}", access, "16777235" + end)
        try write("{\"photo:d\":{\"path\":\"/d\"}}", access, "16777234-\(identity.inode)-1.json")
        try write("damaged", access, "16777236" + end)
        try await visit(folder)
        XCTAssertEqual(text(try stateFolder(), "approvals.json"), "{\"photo:a\":{\"path\":\"/a\"},\"photo:c\":{\"path\":\"/c\"}}")
    }

    func testReadOnlyShowsWhatTheUserAllowedIn1_0() async throws {
        let folder = try makeBook()
        try leaveState(folder, sync: Self.remote)
        let session = try await open(folder, access: .readOnly)
        let approvals = await session.approvals
        XCTAssertEqual(approvals.map { String(decoding: $0, as: UTF8.self) },
                       text(locations.electronApprovals!, try FolderIdentity.electronKey(of: folder.path) + ".json"))
        await session.close()
        XCTAssertEqual(try names(), [])
        // Taken over, only what is here counts.
        try await visit(folder)
        try write("{}", try stateFolder(), "approvals.json")
        let later = try await open(folder, access: .readOnly)
        let now = await later.approvals
        XCTAssertEqual(now, Data("{}".utf8))
        await later.close()
    }

    // MARK: - Two folders with one id

    /// Which of the two is the book, by what their sync records say, whichever is opened first.
    func testTheCopyThatSyncsIsTheBook() async throws {
        guard try findsFolders() else { throw XCTSkip("the volume cannot say where the other folder is") }
        let stopped = "\"enabled\":false"
        // What the sync records of the book and of the other folder say, given the id.
        let cases: [(String, (String) -> [String], (String) -> [String]?)] = [
            ("never synced", { [Self.remote, Self.synced($0)] }, { _ in nil }),
            ("Sync This Copy Instead", { [Self.remote, "\"enabled\":true", Self.synced($0)] }, { [Self.remote, stopped, Self.synced($0)] }),
            ("before its first sync", { _ in [Self.remote, "\"enabled\":true"] }, { [Self.remote, stopped, Self.synced($0)] }),
            ("a record without an id", { _ in [Self.remote, Self.synced(nil)] }, { _ in nil }),
            ("a stopped one is still the one that synced", { [Self.remote, stopped, Self.synced($0)] }, { _ in nil }),
            ("a record of another book says nothing", { _ in [stopped, Self.synced(nil)] }, { _ in [Self.remote, Self.synced(UUID().uuidString)] }),
        ]
        for (name, book, other) in cases {
            for bookFirst in [true, false] {
                let folder = try makeBook("\(name) \(bookFirst).imageflow"), first = Self.id
                let duplicate = try copy(folder, "\(name) \(bookFirst) copy.imageflow")
                try leaveState(folder, sync: book(first).joined(separator: ","))
                if let records = other(first) { try leaveState(duplicate, sync: records.joined(separator: ",")) }
                for folder in bookFirst ? [folder, duplicate] : [duplicate, folder] { try await visit(folder) }
                let (mine, theirs) = (try await visit(folder), try await visit(duplicate))
                XCTAssertEqual(mine.id, first, "\(name), book first: \(bookFirst)")
                XCTAssertNotEqual(theirs.id, first)
                XCTAssertEqual(text(try stateFolder(first), "sync/sync.json"), text(try electronFolder(folder), "sync/sync.json"))
                let kept = text(try stateFolder(theirs.id), "sync/sync.json")
                XCTAssertEqual(kept, other(first)?.contains(stopped) == true ? "{\"enabled\":false,\"version\":1}" : nil, "what the user chose for the copy")
            }
        }
    }

    /// The book that syncs is on a disk that is not connected, and was never open in this app.
    func testACopyOfASyncedBookThatIsOffline() async throws {
        for answer in [BookAnswer.same, .separate] {
            let folder = try makeBook("\(answer).imageflow")
            let state = try leaveState(folder, sync: Self.remote, Self.synced(Self.id))
            let duplicate = try copy(folder, "\(answer) copy.imageflow")
            try FileManager.default.removeItem(at: folder)
            let key = "volume-00000000-1111-2222-3333-444444444444-\(Int.random(in: 1000...9999))-6"
            for place in [locations.electronApprovals!, locations.electronSources!] {
                for name in try BookFiles.names(in: place.path) { try FileManager.default.moveItem(at: place.appendingPathComponent(name), to: place.appendingPathComponent(key + ".json")) }
            }
            try FileManager.default.moveItem(at: state, to: state.deletingLastPathComponent().appendingPathComponent(key))
            let visit = try await visit(duplicate)
            XCTAssertEqual(visit.question?.kind, .moved(lastSeen: nil, diskConnected: false))
            XCTAssertNotEqual(visit.id, Self.id)
            XCTAssertNil(text(try stateFolder(visit.id), "sync/sync.json"))
            let answered = try await self.visit(duplicate, answer: answer).id
            XCTAssertEqual(answered == Self.id, answer == .same)
            XCTAssertEqual(text(BookClaim.url(answered, locations), "sync/sync.json") != nil, answer == .same)
            XCTAssertEqual(text(BookClaim.url(answered, locations), "approvals.json") != nil, answer == .same)
            for place in [locations.electronState!, locations.electronApprovals!, locations.electronSources!] { try FileManager.default.removeItem(at: place) }
        }
    }

    /// And 1.0 was cut off in a pull of it. Its state is half one version's, and only its own folder can be finished.
    func testACopyOfAnOfflineBookWithAnUnfinishedSync() async throws {
        let folder = try makeBook()
        let state = try leaveState(folder, sync: Self.remote, Self.synced(Self.id), "\"pull\":{}")
        let duplicate = try copy(folder, "Copy.imageflow")
        try FileManager.default.removeItem(at: folder)
        let place = state.deletingLastPathComponent().appendingPathComponent("volume-00000000-1111-2222-3333-444444444444-1234-6")
        try FileManager.default.moveItem(at: state, to: place)
        let before = try contents(place), session = try await open(duplicate)
        let question = await session.question
        XCTAssertEqual(question?.kind, .moved(lastSeen: nil, diskConnected: false))
        await assertThrows(.unfinishedSync) { try await session.answer(.same) }
        await session.close()
        XCTAssertEqual(try contents(place), before)
        let id = try await visit(duplicate, answer: .separate).id
        XCTAssertNotEqual(id, Self.id)
        XCTAssertNil(text(try stateFolder(id), "sync/sync.json"))
    }

    /// The choices of a copy that gets an id of its own: how it starts to sync, and where its originals already are.
    func testWhatACopyKeepsOfItsSyncRecord() async throws {
        let folder = try makeBook()
        try await visit(folder)
        for (record, kept) in [(["\"startWith\":\"s\"", "\"copiedFrom\":{\"bookId\":\"b\"}"], "{\"copiedFrom\":{\"bookId\":\"b\"},\"startWith\":\"s\",\"version\":1}"),
                               ([Self.remote, Self.synced(Self.id), "\"abandoned\":{}"], nil), ([Self.remote], nil)] {
            let duplicate = try copy(folder, "Copy \(BookFiles.newName()).imageflow")
            try leaveState(duplicate, sync: record.joined(separator: ","))
            let id = try await visit(duplicate).id
            XCTAssertEqual(text(try stateFolder(id), "sync/sync.json"), kept)
            XCTAssertNil(text(try stateFolder(id), "sync/sync-marks.json"))
        }
    }

    func testAnUnfinishedSyncIsRefusedAlsoWhenItIsInOurState() async throws {
        let folder = try makeBook()
        try await visit(folder)
        try BookClaim.put(Data("{\"version\":1,\"pull\":{}}".utf8), try stateFolder().path, "sync/sync.json")
        await assertThrows(.unfinishedSync) { try await self.open(folder) }
        await assertThrows(.unfinishedSync) { try await self.open(folder, access: .readOnly) }
    }

    // MARK: - 1.0 is running

    /// Answers as `createLockOwner` (desktop/lock-owner.ts) does, once per connection, until it is stopped.
    private final class Owner {
        let folder: String, token = UUID().uuidString.lowercased()
        private let listener: Int32
        var endpoint: String { folder + "/s" }

        init(answers: Bool = true) throws {
            var template = Array("/private/tmp/if-owner-XXXXXX".utf8CString)
            folder = String(cString: mkdtemp(&template))
            listener = socket(AF_UNIX, SOCK_STREAM, 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let path = Array((folder + "/s").utf8)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard bound == 0, Darwin.listen(listener, 8) == 0 else { throw Injected() }
            guard answers else { return }
            // Other names than the properties: Swift 6.3 reads `listener` further up as this later constant.
            let (listening, secret) = (listener, token)
            Thread.detachNewThread {
                while true {
                    let client = accept(listening, nil, nil)
                    guard client >= 0 else { return }
                    var buffer = [UInt8](repeating: 0, count: 128)
                    let count = recv(client, &buffer, 128, 0)
                    let proof = HMAC<SHA256>.authenticationCode(for: Data(buffer[..<max(count - 1, 0)]), using: SymmetricKey(data: Data(secret.utf8)))
                    let answer = Array((proof.map { String(format: "%02x", $0) }.joined() + "\n").utf8)
                    send(client, answer, answer.count, 0)
                    Darwin.close(client)
                }
            }
        }
        /// As a killed process leaves it: the socket's file stays.
        func kill() { shutdown(listener, SHUT_RDWR); Darwin.close(listener) }
        deinit { try? FileManager.default.removeItem(atPath: folder) }
    }

    func testABookThatIsOpenIn1_0IsLeftAlone() async throws {
        let folder = try makeBook()
        let state = try electronFolder(folder)
        let info = try BookFiles.info(folder.path)
        let staging = folder.appendingPathComponent(BookPath.staging())
        try write("being written", folder, staging.lastPathComponent)
        func record(_ owner: Owner, inode: UInt64? = nil, token: String? = nil) -> String {
            "{\"version\":2,\"pid\":1,\"token\":\"\(token ?? owner.token)\",\"endpoint\":\"\(owner.endpoint)\",\"directory\":{\"device\":\"\(info.st_dev)\",\"inode\":\"\(inode ?? info.st_ino)\"}}"
        }
        try FileManager.default.createDirectory(at: state.appendingPathComponent("writer-lock-acquire"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".imageflow"), withIntermediateDirectories: true)
        let before = try contents(folder)
        let live = try Owner(), silent = try Owner(answers: false), dead = try Owner()
        dead.kill()
        for (place, name) in [(state, "writer.lock"), (state, "writer-lock-acquire/owner.json"), (folder, ".imageflow/writer.lock")] {
            // The silent one is waited for, three quarters of a second: without the full run in one place.
            for owner in isFullRun || name == "writer.lock" ? [live, silent] : [live] {
                try write(record(owner), place, name)
                await assertThrows(.alreadyOpen) { try await self.open(folder) }
            }
            try FileManager.default.removeItem(at: place.appendingPathComponent(name))
        }
        XCTAssertEqual(try contents(folder), before)
        XCTAssertEqual(try names(), [])
        // Looking at it does no harm.
        try write(record(live), state, "writer.lock")
        try await open(folder, access: .readOnly).close()

        // The version before named only the process: this one, and one whose number was given out again.
        try write("{\"version\":1,\"pid\":\(getpid()),\"token\":\"\(live.token)\"}", state, "writer.lock")
        await assertThrows(.alreadyOpen) { try await self.open(folder) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -40 * 86400)], ofItemAtPath: state.path + "/writer.lock")
        try await open(folder).close()
        for stale in [record(dead), record(live, inode: 1), record(live, token: UUID().uuidString), "damaged",
                      "{\"version\":1,\"pid\":2147483647,\"token\":\"\(live.token)\"}"] {
            try write(stale, state, "writer.lock")
            try await open(folder).close()
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        live.kill()
        silent.kill()
    }
}
