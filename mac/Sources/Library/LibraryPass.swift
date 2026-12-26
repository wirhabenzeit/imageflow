import CryptoKit
import Foundation
import ImageFlowBookCore
import ImageFlowSync
import ImageFlowTemplateCompiler

/// Why the library as a whole does not sync.
public enum LibrarySyncError: Error, Equatable, LocalizedError {
    /// It last synced with another one, and the user has not said that it should with this.
    case otherRemote
    case newerFormat
    /// `template-library-sync.json`. Without it a template that was removed elsewhere cannot be told from one that is new here.
    case unreadableRecord

    public var errorDescription: String? {
        switch self {
        case .otherRemote: return "This Mac’s templates last synced with another iCloud account or folder. Choose Sync Templates Here to sync them with this one. Nothing was sent or changed."
        case .newerFormat: return "The templates were synced by a newer version of ImageFlow. Update ImageFlow to sync them. The library on this Mac was not changed."
        case .unreadableRecord: return "ImageFlow could not read what it noted of the sync of the templates. The library was not changed."
        }
    }
}

/// What a pass over the library has done.
public struct LibrarySyncOutcome: Equatable, Sendable {
    /// One that was left as it is, and is tried again.
    public struct Failure: Equatable, Sendable {
        public let template: String, message: String
        public init(_ template: String, _ message: String) { (self.template, self.message) = (template, message) }
    }
    /// The IDs of templates: sent, or their removal; taken in; removed here, as on another Mac.
    public var sent: [String] = [], taken: [String] = [], removed: [String] = []
    /// Of those taken or removed the ones that had been changed here, too. The change of this Mac is in the Trash, and on the remote.
    public var lost: [String] = []
    public var failed: [Failure] = []
    public var hasNoRoom = false
    public init() {}
}

/// What need not be asked again of one remote while the app runs.
struct LibrarySyncMemory: Sendable {
    /// Records, by their keys: they never change.
    var operations: [String: TemplateOperation] = [:]
    /// Changes whose templates this app cannot load, and why. Their archives are not fetched each time to find that out.
    var refused: [String: String] = [:]
}

/// One reconciliation of the library with a remote: `syncTemplateLibrary` of desktop/template-library-sync.ts, over the same records.
///
/// First it sends what has changed here since the change that this Mac and the remote last had in common, then it takes in what the remote has. Of changes that two Macs made after the same one, the one that was stored last
/// holds on every Mac. So whatever is replaced here was sent before, and goes to the Trash.
struct LibraryPass {
    let library: TemplateLibrary, remote: SyncRemote, record: URL
    /// The user wants this remote, whatever the library synced with before.
    let adopts: Bool

    private struct Winner {
        let key: String, template: String, revision: Int, id: String, time: Date
        var operation: TemplateOperation?
        /// The later revision, then the time, then the ID (`currentTemplateLibraryOperations`). Times count in milliseconds, as there: all Macs have to see the same one win.
        func isBefore(_ other: Winner) -> Bool {
            if revision != other.revision { return revision < other.revision }
            let mine = Int64((time.timeIntervalSince1970 * 1000).rounded()), its = Int64((other.time.timeIntervalSince1970 * 1000).rounded())
            return mine != its ? mine < its : id < other.id
        }
    }
    /// Not the fault of one template: the pass ends.
    private struct Ends: Error { let cause: any Error }

    /// `outcome` also has what was done before it failed.
    func run(_ memory: inout LibrarySyncMemory, _ outcome: inout LibrarySyncOutcome) async throws {
        do { try await reconcile(&memory, &outcome) } catch let error as Ends { throw error.cause } catch SyncFormatError.newer { throw LibrarySyncError.newerFormat } catch SyncRemoteError.newerFormat { throw LibrarySyncError.newerFormat }
    }

    private func reconcile(_ memory: inout LibrarySyncMemory, _ outcome: inout LibrarySyncOutcome) async throws {
        let saved: TemplateSyncRecord
        do { saved = try TemplateSyncRecord.read(Data(contentsOf: record)) ?? { throw LibrarySyncError.unreadableRecord }() } catch CocoaError.fileReadNoSuchFile { saved = TemplateSyncRecord() } catch { throw LibrarySyncError.unreadableRecord }
        var identity = try await remote.readIdentityIfAny()
        if let last = saved.lastRemote, last != identity, !adopts { throw LibrarySyncError.otherRemote }
        let stock = try await library.stock()
        if identity == nil {
            // Nothing is written where there is nothing to sync.
            guard !stock.templates.isEmpty || saved.lastRemote != nil else { return }
            identity = try await remote.identity()
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-template-sync-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        var notes = Notes(file: record, saved, identity!), held: Set<String> = []
        var winners = try await winners(&memory, &outcome, &held)
        for (id, why) in stock.unclear.sorted(by: { $0.key < $1.key }) where held.insert(id).inserted {
            if let why { outcome.failed.append(.init(id, why)) }
        }
        // With a library that is gone this Mac is like a new one.
        if !stock.tellsRemoved { for (id, common) in notes.common where common.hash != nil && stock.templates[id] == nil && !stock.unclear.keys.contains(id) { notes.common[id] = nil } }
        let before = notes.common

        for id in Set(before.keys).union(stock.templates.keys).union(winners.keys).sorted() where !held.contains(id) {
            try Task.checkCancellation()
            let mine = stock.templates[id], common = before[id], winner = winners[id]
            // The remote lacks what this Mac knows it had: put back from a backup, or still arriving. That is said again, and not that this Mac has something new, which would win over a change that was made after it and arrives late.
            let isBehind = common.map { $0.revision > winner?.revision ?? 0 } ?? false
            let revision: Int
            if let common, common.hash == mine {
                guard isBehind, mine != nil || winner != nil else { continue }
                revision = common.revision
            } else {
                if mine == nil, common == nil { continue }
                if let winner, winner.operation?.state.hash == mine, !isBehind { continue }
                revision = (common?.revision ?? 0) + 1
            }
            let isDone = try await each(id, &outcome) { outcome in
                if outcome.hasNoRoom { throw SyncStoreError(.full) }
                // The user has just changed it. The next pass sends that.
                guard let sent = try await send(id, mine, revision, scratch) else { return false }
                memory.operations[sent.key] = sent.operation
                outcome.sent.append(id)
                if let winner, sent.isBefore(winner) { return true }
                winners[id] = sent
                try notes.note(id, sent.operation!)
                return true
            }
            if !isDone { held.insert(id) }
        }

        for (id, winner) in winners.sorted(by: { $0.key < $1.key }) where !held.contains(id) {
            try Task.checkCancellation()
            guard let operation = winner.operation else { continue }
            let mine = stock.templates[id]
            if mine == operation.state.hash {
                notes.common[id] = .init(hash: mine, revision: operation.revision)
                continue
            }
            let isLost = mine != nil && before[id]?.hash != mine
            _ = try await each(id, &outcome) { outcome in
                switch operation.state {
                case .removed:
                    // A change that the user made meanwhile stays, and is sent with the next pass; so below.
                    guard try await library.removed(id, mine!) else { return false }
                    outcome.removed.append(id)
                case .present(let hash, let archive):
                    if let why = memory.refused[winner.key] { throw TemplateProblem(why) }
                    let file = scratch.appendingPathComponent(archive + "." + TemplateArchive.fileExtension)
                    defer { try? FileManager.default.removeItem(at: file) }
                    guard try await remote.store.download(TemplateOperation.archives + archive, to: file) else { throw TemplateProblem("It is still being uploaded by another Mac.") }
                    let bytes = try Data(contentsOf: file), snapshot: TemplateSnapshot
                    do {
                        guard SyncDigest.of(bytes) == archive else { throw TemplateProblem("What was downloaded does not match its sync record.") }
                        snapshot = TemplateSnapshot(files: try TemplateArchive.files(in: bytes))
                        try await library.check(snapshot, id, hash)
                    } catch let error where TemplateLibrary.isFault(error) {
                        // It never gets better.
                        memory.refused[winner.key] = TemplateLibrary.problem(error).message
                        throw error
                    }
                    guard try await library.take(snapshot, id: id, hash: hash, inPlaceOf: mine) else { return false }
                    outcome.taken.append(id)
                }
                if isLost { outcome.lost.append(id) }
                try notes.note(id, operation)
                return true
            }
        }
        try notes.finish()
    }

    /// What is wrong with one template does not keep the others from syncing. What is wrong with the storage would be so for all.
    private func each(_ id: String, _ outcome: inout LibrarySyncOutcome, _ body: (inout LibrarySyncOutcome) async throws -> Bool) async throws -> Bool {
        do { return try await body(&outcome) } catch {
            try Task.checkCancellation()
            if error is CancellationError || error is Ends || error is SyncRemoteError { throw error }
            if let store = error as? SyncStoreError {
                guard store.kind == .full || store.kind == .digestMismatch else { throw error }
                if store.kind == .full { outcome.hasNoRoom = true }
            }
            outcome.failed.append(.init(id, TemplateLibrary.problem(error).message))
            return false
        }
    }

    // MARK: The remote

    /// The change of each template that holds. Only these are read, not the whole history. One that cannot be read yet is not taken for none: this Mac would send its older version after it, which would then win.
    private func winners(_ memory: inout LibrarySyncMemory, _ outcome: inout LibrarySyncOutcome, _ held: inout Set<String>) async throws -> [String: Winner] {
        var winners: [String: Winner] = [:]
        let listed = try await remote.store.list(TemplateOperation.operations)
        for entry in listed {
            guard let place = TemplateOperation.place(of: entry.key) else { continue }
            let next = Winner(key: entry.key, template: place.template, revision: place.revision, id: place.id, time: entry.lastModified)
            if winners[place.template]?.isBefore(next) ?? true { winners[place.template] = next }
        }
        let keys = Set(listed.map(\.key))
        (memory.operations, memory.refused) = (memory.operations.filter { keys.contains($0.key) }, memory.refused.filter { keys.contains($0.key) })
        for (id, winner) in winners.sorted(by: { $0.key < $1.key }) {
            try Task.checkCancellation()
            if let known = memory.operations[winner.key] {
                winners[id]?.operation = known
                continue
            }
            let bytes = try await remote.store.get(winner.key)
            if let bytes, let operation = try TemplateOperation.read(stored: bytes), operation.key == winner.key {
                memory.operations[winner.key] = operation
                winners[id]?.operation = operation
                continue
            }
            held.insert(id)
            outcome.failed.append(.init(id, bytes == nil ? "Its latest change has not arrived yet." : "Its sync record is damaged. It was not changed on this Mac."))
        }
        return winners
    }

    /// Stores the version here, or that there is none, after the archive it needs. nil if the library has another one by now.
    private func send(_ id: String, _ hash: String?, _ revision: Int, _ scratch: URL) async throws -> Winner? {
        var state = TemplateOperation.State.removed
        if let hash {
            guard let files = try await library.files(of: id, hash) else { return nil }
            let file = scratch.appendingPathComponent(UUID().uuidString + "." + TemplateArchive.fileExtension), archive = try TemplateArchive.data(of: files), digest = SyncDigest.of(archive)
            try archive.write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            try await remote.beforeCommit()
            try await remote.store.putIfAbsent(TemplateOperation.archives + digest, .file(file), sha256: digest)
            state = .present(hash: hash, archive: digest)
        }
        let operation = TemplateOperation(id: Self.id(of: id, revision, state), template: id, revision: revision, state: state), bytes = try operation.stored()
        try await remote.beforeCommit()
        try await remote.store.putIfAbsent(operation.key, .bytes(bytes))
        guard let stored = try await remote.store.head(operation.key) else { throw TemplateProblem("Its change did not arrive in the sync storage.") }
        return Winner(key: operation.key, template: id, revision: revision, id: operation.id, time: stored.lastModified, operation: operation)
    }

    /// Of what the change says, so that one whose answer was lost is the same when it is sent again, and keeps its time: with an ID of its own it would win over a change that another Mac made in between.
    private static func id(of template: String, _ revision: Int, _ state: TemplateOperation.State) -> String {
        var text = "\(template)\n\(revision)\n"
        if case .present(let hash, let archive) = state { text += hash + "\n" + archive }
        var bytes = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        // The form of a UUID that was made of something.
        bytes[6] = bytes[6] & 0x0F | 0x80
        bytes[8] = bytes[8] & 0x3F | 0x80
        let digits = bytes.map { String(format: "%02x", $0) }
        return [digits[0..<4], digits[4..<6], digits[6..<8], digits[8..<10], digits[10..<16]].map { $0.joined() }.joined(separator: "-")
    }

    // MARK: What was noted

    /// Written after each template that was sent or taken in, so that a pass that is cut off is not taken for changes of the user.
    private struct Notes {
        let file: URL, remote: String
        private var saved: TemplateSyncRecord, record: TemplateSyncRecord
        var common: [String: TemplateSyncRecord.Common] { get { record.remotes[remote] ?? [:] } set { record.remotes[remote] = newValue } }

        init(file: URL, _ saved: TemplateSyncRecord, _ remote: String) { (self.file, self.saved, record, self.remote) = (file, saved, saved, remote) }

        mutating func note(_ id: String, _ operation: TemplateOperation) throws {
            common[id] = .init(hash: operation.state.hash, revision: operation.revision)
            try write()
        }
        /// Only a whole pass makes this the remote of the library.
        mutating func finish() throws {
            record.lastRemote = remote
            try write()
        }
        private mutating func write() throws {
            guard record != saved else { return }
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try record.encoded().write(to: file, options: .atomic)
            } catch { throw Ends(cause: error) }
            saved = record
        }
    }
}
