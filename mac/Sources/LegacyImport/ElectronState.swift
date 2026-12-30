import CryptoKit
import Foundation
import ImageFlowBook

/// What ImageFlow 1.0 (Electron) keeps of one book folder outside it. It is only
/// read, except that a save (`PendingSave.finishElectron`) and a pull (`ElectronPull`) they left unfinished are ended.
struct ElectronState: FormerBook {
    let key: String
    let locations: BookLocations
    /// `persistence/<key>`.
    let state: StateFolder?

    init(_ folder: String, _ locations: BookLocations) throws { try self.init(key: try FolderIdentity.electronKey(of: folder), locations) }

    init(key: String, _ locations: BookLocations) throws {
        (self.key, self.locations) = (key, locations)
        state = try locations.electronState.flatMap { try StateFolder(existing: $0.appendingPathComponent(key, isDirectory: true)) }
    }

    var identity: FolderIdentity? { FolderIdentity(electronKey: key) }
    var hasState: Bool { state != nil }
    func sync() throws -> StateFolder.Sync? { try state?.sync() }
    func choices() throws -> Data? { try state?.choices() }
    func syncFiles() throws -> [String: Data] {
        var files: [String: Data] = [:]
        for name in ["sync/sync.json", "sync/sync-marks.json", "sync/sync-cover.json"] { files[name] = try state?.bytes(name) }
        return files
    }
    /// Looked for only until the folder is settled: Electron writes no journal after that, unless it is used again beside this app, and then the next start finds it
    /// (`LegacyImport.importBooks`).
    func unfinishedSave(in folder: String) throws -> PendingSave? { try isSettled ? nil : PendingSave.findElectron(folder: folder, state: state) }
    func finishSave(in folder: String, probe: @escaping @Sendable (SaveStep) throws -> Void) throws {
        if try !isSettled { try PendingSave.finishElectron(folder: folder, state: state, probe: probe) }
    }

    // MARK: - Taken over once

    private var record: ImportRecord { ImportRecord(locations) }
    /// What builds before the record wrote when they had taken a book's state over: an empty file of the key's name. It still counts.
    private var marker: String { locations.books.path + "/taken-over/" + key }
    var hasMarker: Bool { get throws { try BookFiles.allows(marker, F_OK) } }

    /// Without it, state that is lost here later would come back from 1.0 as it was then: with an old sync base, and with approvals the user has taken back since.
    var isTaken: Bool { get throws { try record.entry(ImportRecord.book(key))?.taken == true || hasMarker } }
    /// Nothing of this folder is left to import: its state was taken, and the book has been opened since.
    var isSettled: Bool { get throws { try record.entry(ImportRecord.book(key))?.isDone == true } }

    /// The book was claimed with all that was here of it.
    func noteTaken() throws { try record.note(ImportRecord.book(key), .init(taken: true)) }

    // MARK: - What the user allowed

    /// What the user allowed this very folder. As `readSourceRegistry` (desktop/source-identity.ts): a record that exists is
    /// final, also when it is damaged. Before it, older releases used the device number, which changes; of those, entries
    /// that contradict each other count for nothing.
    func approvals() throws -> Data? {
        guard let folder = try locations.electronApprovals.flatMap(StateFolder.init(existing:)) else { return nil }
        if let bytes = try folder.bytes(key + ".json") { return JSONObject(bytes) == nil ? nil : bytes }
        guard let identity = FolderIdentity(electronKey: key), identity.inode != 0, identity.birth > 0 else { return nil }
        var merged: [String: Any] = [:], contradicted: Set<String> = []
        for name in try BookFiles.names(in: folder.path).sorted()
        where name.range(of: "^[0-9]+-\(identity.inode)-\(identity.birth)\\.json$", options: .regularExpression) != nil {
            let entries = try folder.bytes(name).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            for (entry, value) in entries ?? [:] {
                if let other = merged[entry], !(other as AnyObject).isEqual(value) { contradicted.insert(entry) } else { merged[entry] = value }
            }
        }
        for entry in contradicted { merged[entry] = nil }
        return merged.isEmpty ? nil : try JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// Where the previews of linked pictures are, by which they are shown while the original's disk is not connected.
    func sources() throws -> Data? { try locations.electronSources.flatMap(StateFolder.init(existing:))?.bytes(key + ".json") }

    /// The history of saves; releases before ADR 0010 kept it inside the book.
    func ledger(of folder: String?) throws -> Data? {
        if let bytes = try state?.bytes("history/ledger.jsonl") { return bytes }
        return try folder.flatMap(BookFormat.earlyFolder).flatMap { try StateFolder(existing: URL(fileURLWithPath: $0 + "/history")) }?.bytes("ledger.jsonl")
    }

    // MARK: - Who else has the book open

    /// Whether 1.0 has the book open for editing now, by the test it uses itself (`ownerLive`,
    /// desktop/persistence.ts): the owner of a lock listens on a socket and proves that it knows the lock's token. A lock
    /// whose owner is gone counts for nothing, and neither does a record that names no owner.
    ///
    /// Asked only until the folder is settled. The bridge release that takes the lock of #821 (`FileLock.acrossApps`) makes this needless; until that is the oldest Electron
    /// app expected beside this one, it stays (#803).
    func isOpen(_ folder: String) throws -> Bool { try !isSettled && isOpenNow(folder) }

    /// The same whatever the record says: for a pull that Electron staged, which is found when the record says that nothing was left.
    func isOpenNow(_ folder: String) throws -> Bool {
        let info = try BookFiles.info(folder, following: true)
        // Before ADR 0010 the lock was in the book.
        let places = [state?.path, BookFormat.earlyFolder(in: folder)].compactMap { $0 }.flatMap { [$0 + "/writer.lock", $0 + "/writer-lock-acquire/owner.json"] }
        return try places.contains { path in
            guard let bytes = try BookFiles.answer({ try BookFiles.read(path, maximum: 2048) }), let owner = JSONObject(bytes), let token = owner.string("token"),
                  let pid = owner.integer("pid").flatMap(Int32.init(exactly:)), pid > 0 else { return false }
            guard let endpoint = owner.string("endpoint") else { return Self.isRunning(pid, since: path) }
            if let directory = owner.object("directory"),
               directory.string("device") != String(info.st_dev) || directory.string("inode") != String(info.st_ino) { return false }
            return Self.answers(endpoint, token)
        }
    }

    /// Old records name only the process, whose number may be another's by now: one that started after the record was written.
    private static func isRunning(_ pid: Int32, since record: String) -> Bool {
        #if os(macOS)
        guard kill(pid, 0) == 0 || errno == EPERM else { return false }
        var process = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &process, size) == size, let written = try? BookFiles.info(record).st_mtimespec.tv_sec else { return true }
        return Int(process.pbi_start_tvsec) <= written
        #else
        return false
        #endif
    }

    /// `isLockOwnerAlive` (desktop/lock-owner.ts). One that listens and does not answer counts as busy.
    private static func answers(_ endpoint: String, _ token: String) -> Bool {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(endpoint.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        let connection = socket(AF_UNIX, SOCK_STREAM, 0)
        guard connection >= 0 else { return true }
        defer { Darwin.close(connection) }
        var on: Int32 = 1, limit = timeval(tv_sec: 0, tv_usec: 750_000)
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] { setsockopt(connection, SOL_SOCKET, option, &limit, socklen_t(MemoryLayout<timeval>.size)) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(connection, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        // The socket is left when its process was killed, and then nobody listens.
        guard connected == 0 else { return ![ENOENT, ENOTDIR, ECONNREFUSED, ENOTSOCK].contains(errno) }
        let challenge = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        let question = Array((challenge + "\n").utf8)
        guard send(connection, question, question.count, 0) == question.count else { return true }
        var answer: [UInt8] = [], buffer = [UInt8](repeating: 0, count: 128)
        while answer.count < 65 {
            let count = recv(connection, &buffer, buffer.count, 0)
            guard count > 0 else { return true }
            answer += buffer[..<count]
        }
        let proof = HMAC<SHA256>.authenticationCode(for: Data(challenge.utf8), using: SymmetricKey(data: Data(token.utf8)))
        // With another answer it is not the owner of this lock.
        return String(decoding: answer, as: UTF8.self) == proof.map { String(format: "%02x", $0) }.joined() + "\n"
    }
}
