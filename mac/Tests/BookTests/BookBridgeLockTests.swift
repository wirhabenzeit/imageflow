import XCTest
@testable import ImageFlowBook

/// One writer per book across this app and the Electron bridge (BridgeLock.swift, #821). The bridge is stood in for by what
/// it starts to hold the lock: `/usr/bin/lockf` on the same file, running `cat` on a pipe that closes when the app is gone
/// (desktop/shared-lock.ts). tests/shared-lock.test.ts has the other half, with `lockf` standing in for this app.
final class BookBridgeLockTests: BookTestCase {
    /// As desktop/shared-lock.ts names it.
    private func lockFile(_ folder: URL) throws -> String {
        let info = try BookFiles.info(folder.path, following: true)
        return locations.books.path + "/writers/\(info.st_ino)-\(nanoseconds(info.st_birthtimespec)).lock"
    }

    /// The bridge with the book open.
    private final class Bridge: @unchecked Sendable {
        let process = Process()
        private let life = Pipe(), said = Pipe(), ended = DispatchSemaphore(value: 0)
        /// Whether it has the lock: false when somebody else had it.
        let holds: Bool

        init(_ file: String) throws {
            try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            process.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
            process.arguments = ["-k", "-s", "-t", "0", file, "/bin/sh", "-c", "echo held; exec /bin/cat >/dev/null"]
            (process.standardInput, process.standardOutput, process.standardError) = (life, said, FileHandle.nullDevice)
            // Not `waitUntilExit`, which waits for ever on another thread than the one that started it.
            process.terminationHandler = { [ended] _ in ended.signal() }
            try process.run()
            try said.fileHandleForWriting.close()
            // Its word, or the end of its output when it was refused.
            holds = !said.fileHandleForReading.availableData.isEmpty
            if !holds { wait() }
        }

        private func wait() {
            ended.wait()
            ended.signal()
        }

        /// The book is closed there, or the app is gone, however it went: its end of the pipe closes.
        func end() {
            try? life.fileHandleForWriting.close()
            wait()
        }
    }

    /// Whether the lock can be had right now, as the bridge asks: 75 is `lockf`'s answer for one that is taken.
    private func isFree(_ file: String) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
        process.arguments = ["-k", "-s", "-t", "0", file, "/usr/bin/true"]
        try process.run()
        process.waitUntilExit()
        XCTAssertTrue([0, 75].contains(process.terminationStatus), "lockf answered \(process.terminationStatus)")
        return process.terminationStatus == 0
    }

    func testABookTheBridgeHasOpenIsRefused() async throws {
        let folder = try makeBook()
        // A file of a save of the bridge's that is under way, which a claim would sweep. Nothing of it is touched.
        try write("being written", folder, BookPath.staging())
        let before = try contents(folder)
        let bridge = try Bridge(try lockFile(folder))
        XCTAssertTrue(bridge.holds)
        await assertThrows(.alreadyOpen) { try await self.open(folder) }
        XCTAssertEqual(try contents(folder), before)
        XCTAssertEqual(try names(), [], "state was made for a book that is open elsewhere")
        // Reading it takes no lock.
        try await open(folder, access: .readOnly).close()
        // The app gone, in any way: the kernel has dropped the lock, and there is nothing to judge.
        bridge.end()
        try await open(folder).close()
    }

    func testTheBridgeIsRefusedABookThatIsOpenHere() async throws {
        let folder = try makeBook()
        let session = try await open(folder), file = try lockFile(folder)
        XCTAssertFalse(try isFree(file))
        XCTAssertFalse(try Bridge(file).holds)
        // A rename keeps the folder, and so the lock.
        let renamed = folder.deletingLastPathComponent().appendingPathComponent("Renamed.imageflow")
        try FileManager.default.moveItem(at: folder, to: renamed)
        XCTAssertEqual(try lockFile(renamed), file)
        XCTAssertFalse(try isFree(file))
        await session.close()
        XCTAssertTrue(try isFree(file))
        let bridge = try Bridge(file)
        XCTAssertTrue(bridge.holds)
        bridge.end()
    }

    /// A copy is another folder, and is not kept out by the original being open in the other app.
    func testACopyHasItsOwnLock() async throws {
        let folder = try makeBook()
        let other = try copy(folder, "Copy.imageflow")
        XCTAssertNotEqual(try lockFile(folder), try lockFile(other))
        let bridge = try Bridge(try lockFile(folder))
        try await open(other).close()
        bridge.end()
    }

    func testOpenedAtTheSameMomentOneHasTheBook() async throws {
        let folder = try makeBook()
        let file = try lockFile(folder)
        for round in 0..<(isFullRun ? 40 : 8) {
            async let theirs = Task.detached { try Bridge(file) }.value
            let session = try? await open(folder)
            let bridge = try await theirs
            XCTAssertNotEqual(session != nil, bridge.holds, "round \(round): here \(session != nil), there \(bridge.holds)")
            await session?.close()
            if bridge.holds { bridge.end() }
            XCTAssertTrue(try isFree(file), "round \(round)")
        }
    }

    /// An opening that ends in an error gives the lock back, whether that comes between taking it and the claim, in the claim or after it; and a
    /// book has one lock file, however often it is opened.
    func testABookThatCouldNotBeOpenedIsFree() async throws {
        let folder = try makeBook(), file = try lockFile(folder)
        // An interrupted save whose manifest cannot be put back, which is tried once the lock is held and before the claim.
        let project = folder.path + "/project.json", aside = folder.path + "/" + BookPath.aside("project.json")
        try FileManager.default.moveItem(atPath: project, toPath: aside)
        let refused = Box(0)
        do {
            _ = try await BookFiles.$fault.withValue({ call, path in
                guard call == .rename, path.hasPrefix(folder.path + "/") else { return nil }
                refused.value += 1
                return EIO
            }) { try await self.open(folder) }
            XCTFail("opened")
        } catch { XCTAssertNotEqual(error as? BookError, .alreadyOpen) }
        XCTAssertGreaterThan(refused.value, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: aside))
        XCTAssertTrue(try isFree(file))
        try await open(folder).close()
        XCTAssertTrue(FileManager.default.fileExists(atPath: project))

        for project in ["{", Self.project("Future", version: 9), Self.project("rules-refuse")] {
            try write(project, folder, "project.json")
            do {
                _ = try await open(folder)
                XCTFail("opened")
            } catch { XCTAssertNotEqual(error as? BookError, .alreadyOpen) }
            XCTAssertTrue(try isFree(file), project)
        }
        try write(Self.project("Before"), folder, "project.json")
        for _ in 0..<3 { try await open(folder).close() }
        XCTAssertEqual(try BookFiles.names(in: (file as NSString).deletingLastPathComponent), [(file as NSString).lastPathComponent])
        XCTAssertEqual(try BookFiles.info(file).st_size, 0)
    }

    /// A program that does not coordinate puts another folder in the book's place while it is being opened: the lock is not that folder's.
    func testAFolderPutInPlaceOfTheLockedOneIsNotOpened() async throws {
        // While the lock is being taken, and in the claim, which takes this lock.
        for (round, moment) in ["/writers/", "/claims.lock"].enumerated() {
            let folder = try makeBook("\(round).imageflow"), old = work.appendingPathComponent("\(round)-old.imageflow")
            let other = try copy(folder, "\(round)-other.imageflow"), before = try contents(other)
            let (first, second) = (try lockFile(folder), try lockFile(other)), swapped = Box(false)
            await assertThrows(.busy) {
                try await BookFiles.$fault.withValue({ call, path in
                    guard call == .lock, path.contains(moment), !swapped.value else { return nil }
                    swapped.value = true
                    try? FileManager.default.moveItem(at: folder, to: old)
                    try? FileManager.default.moveItem(at: other, to: folder)
                    return nil
                }) { try await self.open(folder) }
            }
            XCTAssertTrue(swapped.value, moment)
            XCTAssertEqual(try lockFile(folder), second, moment)
            XCTAssertEqual(try contents(folder), before, moment)
            XCTAssertTrue(try isFree(first) && isFree(second), moment)
            // The next try has the lock of the folder that is there now.
            let session = try await open(folder)
            XCTAssertFalse(try isFree(second), moment)
            await session.close()
        }
    }

    /// The same for a book that has moved to another disk while it is open.
    func testAFolderPutInPlaceOfTheOneABookMovedToIsNotTaken() async throws {
        let folder = try makeBook(), moved = try copy(folder, "Moved.imageflow"), other = try copy(folder, "Other.imageflow")
        let session = try await open(folder), old = work.appendingPathComponent("Old.imageflow"), first = try lockFile(moved), swapped = Box(false)
        try FileManager.default.removeItem(at: folder)
        await assertThrows(.busy) {
            try await BookFiles.$fault.withValue({ call, path in
                guard call == .lock, path == first, !swapped.value else { return nil }
                swapped.value = true
                try? FileManager.default.moveItem(at: moved, to: old)
                try? FileManager.default.moveItem(at: other, to: moved)
                return nil
            }) { try await session.moved(to: moved, confirmed: true) }
        }
        XCTAssertTrue(swapped.value)
        XCTAssertTrue(try isFree(first))
        try await session.moved(to: moved, confirmed: true)
        XCTAssertFalse(try isFree(try lockFile(moved)))
        await session.close()
    }

    /// Without the lock there is no editing: nothing else keeps the bridge out.
    func testABookThatCannotBeLockedIsNotOpenedForEditing() async throws {
        let folder = try makeBook()
        try FileManager.default.createDirectory(at: locations.books, withIntermediateDirectories: true)
        try write("in the way", locations.books, "writers")
        let before = try contents(folder)
        do {
            _ = try await open(folder)
            XCTFail("opened without the lock")
        } catch { XCTAssertNotEqual(error as? BookError, .alreadyOpen, "\(error)") }
        XCTAssertEqual(try contents(folder), before)
        try await open(folder, access: .readOnly).close()
    }
}
