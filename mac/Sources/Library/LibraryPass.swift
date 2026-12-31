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

/// A template of this Mac and the one in the storage are different, and nobody has said which of them comes after the other. Both stay as they are until the user has chosen one.
public struct LibrarySyncQuestion: Hashable, Sendable {
    /// The ID here, and the versions; nil if this app cannot load the one here.
    public let template: String, mine: String?, theirs: String
    /// What exactly is compared: another version on either side is another question.
    let hash: String, change: String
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
    /// Of those taken the ones that had another version here, and of those removed the ones that had been changed here. What this Mac had is in the Trash.
    public var lost: [String] = []
    public var questions: [LibrarySyncQuestion] = []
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
    /// Records that are about a template with another ID than their keys say.
    var astray: Set<String> = []
    /// The versions of the templates in the changes with these keys.
    var versions: [String: String] = [:]
    /// The last pass has noted that the library syncs with this remote: the user's wish for that need not be kept.
    var hasJoined = false
}

/// One reconciliation of the library with a remote: `syncTemplateLibrary` of desktop/template-library-sync.ts, over the same records.
///
/// First it sends what has changed here since the change that this Mac and the remote last had in common, then it takes in what the remote has. Of changes that two Macs made after the same one, the one that was stored last
/// holds on every Mac. That says nothing where this Mac has not seen the change of the other one: its own may be much older, and is only stored now. So the higher version holds then, and nothing is removed that was not seen.
/// Without anything in common (the first pass over a remote, or over one that the library has left and come back to) the user is asked, unless the remote has the higher version. What is replaced here goes to the Trash.
struct LibraryPass {
    let library: TemplateLibrary, remote: SyncRemote, record: URL
    /// The user wants this remote, whatever the library synced with before.
    let adopts: Bool
    /// What the user has said to questions of earlier passes: whether the template of this Mac is to hold.
    var answers: [LibrarySyncQuestion: Bool] = [:]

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
        // Before anything is sent: with another remote after this one the user is asked again, also if this pass is cut off.
        try notes.join()
        memory.hasJoined = true
        for (id, why) in stock.unclear.sorted(by: { $0.key < $1.key }) where held.insert(id).inserted {
            if let why { outcome.failed.append(.init(id, why)) }
        }
        // The templates of this Mac by the IDs that the remote has them with, and those that are called otherwise here.
        var here = stock.templates, local: [String: String] = [:]
        for (mine, hash) in stock.templates.sorted(by: { $0.key < $1.key }) where winners[mine] == nil {
            let isOther = { (id: String) in id != mine && TemplateLibrary.isSamePlace(id, mine) }
            guard let its = winners.keys.sorted().first(where: isOther) ?? (notes.common[mine] == nil ? notes.common.keys.sorted().first(where: isOther) : nil) else { continue }
            here[mine] = nil
            let state = winners[its]?.operation?.state
            // It took the place of the one that the remote has: another version of that, and not a removal and a new one.
            if stock.templates[its] == nil, !stock.unclear.keys.contains(its), notes.common[its] != nil || state == .removed || state?.hash == hash {
                (here[its], local[its]) = (hash, mine)
                continue
            }
            // A sync folder may have one place for both, where the other Macs would never see this one.
            held.insert(mine)
            if stock.templates[its] == nil { held.insert(its) }
            outcome.failed.append(.init(mine, "The sync storage has “\(its)”, whose ID differs from “\(mine)” only in upper and lower case. Give one of them another ID."))
        }
        // With a library that is gone this Mac is like a new one.
        if !stock.tellsRemoved { for (id, common) in notes.common where common.hash != nil && here[id] == nil && !stock.unclear.keys.contains(id) { notes.common[id] = nil } }
        let before = notes.common
        var fetched: [String: TemplateSnapshot] = [:]

        for id in Set(before.keys).union(here.keys).union(winners.keys).sorted() where !held.contains(id) {
            try Task.checkCancellation()
            let mine = here[id], common = before[id], winner = winners[id], its = winner?.operation?.state, name = local[id] ?? id
            // The remote lacks what this Mac knows it had: put back from a backup, or still arriving. That is said again, and not that this Mac has something new, which would win over a change that was made after it and arrives late.
            let isBehind = common.map { $0.revision > winner?.revision ?? 0 } ?? false
            var revision = (common?.revision ?? 0) + 1, asks = false
            if let common, common.hash == mine {
                guard isBehind, mine != nil || winner != nil else { continue }
                revision = common.revision
            } else {
                if mine == nil, common == nil { continue }
                if let its, its.hash == mine, !isBehind { continue }
                if let winner, let its, !isBehind, common?.revision != winner.revision || common?.hash != its.hash {
                    // The other Mac has changed what was removed here.
                    if mine == nil { continue }
                    // What is only here is not removed by what was said before this Mac came.
                    if its == .removed { if common == nil { revision = winner.revision + 1 } } else { asks = true }
                }
            }
            if mine == nil, let other = stock.templates.keys.first(where: { TemplateLibrary.isSamePlace($0, id) }) {
                held.insert(id)
                outcome.failed.append(.init(id, "This Mac has “\(other)” in its place, whose ID differs only in upper and lower case."))
                continue
            }
            var takes = false, waits = false
            let isDone = try await each(name, &outcome) { outcome in
                if asks, let winner, let mine {
                    let version = await library.version(of: name, mine), theirs = try await versionOf(winner, &memory, &fetched), order = version.map { compareVersions($0, theirs) }
                    let question = LibrarySyncQuestion(template: name, mine: version, theirs: theirs, hash: mine, change: winner.key)
                    if order == .orderedAscending || answers[question] == false {
                        takes = true
                        return true
                    }
                    // A higher version than one that was changed more often since.
                    if answers[question] == true || common != nil && order == .orderedDescending { revision = winner.revision + 1 } else if common == nil || order == nil {
                        outcome.questions.append(question)
                        waits = true
                        return true
                    }
                }
                if outcome.hasNoRoom { throw SyncStoreError(.full) }
                // The user has just changed it. The next pass sends that.
                guard let sent = try await send(id, name, mine, revision, scratch) else { return false }
                memory.operations[sent.key] = sent.operation
                outcome.sent.append(name)
                if let winner, sent.isBefore(winner) { return true }
                winners[id] = sent
                try notes.note(id, sent.operation!)
                return true
            }
            if takes { continue }
            if !isDone || waits { held.insert(id) }
        }

        for (id, winner) in winners.sorted(by: { $0.key < $1.key }) where !held.contains(id) {
            try Task.checkCancellation()
            guard let operation = winner.operation else { continue }
            let mine = here[id], name = local[id] ?? id
            if mine == operation.state.hash {
                notes.common[id] = .init(hash: mine, revision: operation.revision)
                continue
            }
            _ = try await each(name, &outcome) { outcome in
                switch operation.state {
                case .removed:
                    // A change that the user made meanwhile stays, and is sent with the next pass; so below.
                    guard try await library.removed(name, mine!) else { return false }
                    outcome.removed.append(name)
                    if before[id]?.hash != mine { outcome.lost.append(name) }
                case .present(let hash, _):
                    let snapshot: TemplateSnapshot
                    if let known = fetched[winner.key] { snapshot = known } else { snapshot = try await fetch(winner, &memory) }
                    guard try await library.take(snapshot, id: id, hash: hash, mine: mine == nil ? nil : name, inPlaceOf: mine) else { return false }
                    outcome.taken.append(name)
                    if mine != nil { outcome.lost.append(name) }
                }
                try notes.note(id, operation)
                return true
            }
        }
        try notes.write()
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
        let listed = try await remote.store.list(TemplateOperation.operations), keys = Set(listed.map(\.key))
        memory.operations = memory.operations.filter { keys.contains($0.key) }
        memory.refused = memory.refused.filter { keys.contains($0.key) }
        memory.versions = memory.versions.filter { keys.contains($0.key) }
        memory.astray.formIntersection(keys)
        var changes: [String: [Winner]] = [:], winners: [String: Winner] = [:]
        for entry in listed where !memory.astray.contains(entry.key) {
            guard let place = TemplateOperation.place(of: entry.key) else { continue }
            changes[place.template, default: []].append(Winner(key: entry.key, template: place.template, revision: place.revision, id: place.id, time: entry.lastModified))
        }
        for (id, all) in changes.sorted(by: { $0.key < $1.key }) {
            for var next in all.sorted(by: { $1.isBefore($0) }) {
                try Task.checkCancellation()
                if let known = memory.operations[next.key] { next.operation = known } else {
                    let bytes = try await remote.store.get(next.key), operation = try bytes.flatMap(TemplateOperation.read(stored:))
                    // Of a template whose ID differs in upper and lower case, in a folder that has one place for both. It says nothing about this one.
                    if let operation, operation.key != next.key, operation.key.lowercased() == next.key.lowercased() {
                        memory.astray.insert(next.key)
                        continue
                    }
                    guard let operation, operation.key == next.key else {
                        held.insert(id)
                        outcome.failed.append(.init(id, bytes == nil ? "Its latest change has not arrived yet." : "Its sync record is damaged. It was not changed on this Mac."))
                        winners[id] = next
                        break
                    }
                    memory.operations[next.key] = operation
                    next.operation = operation
                }
                winners[id] = next
                break
            }
        }
        return winners
    }

    /// The template of a change, as its record says it is.
    private func fetch(_ winner: Winner, _ memory: inout LibrarySyncMemory) async throws -> TemplateSnapshot {
        guard case .present(let hash, let archive)? = winner.operation?.state else { throw TemplateProblem("Its sync record is damaged. It was not changed on this Mac.") }
        if let why = memory.refused[winner.key] { throw TemplateProblem(why) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-template-" + UUID().uuidString + "." + TemplateArchive.fileExtension)
        defer { try? FileManager.default.removeItem(at: file) }
        guard try await remote.store.download(TemplateOperation.archives + archive, to: file) else { throw TemplateProblem("It is still being uploaded by another Mac.") }
        let bytes = try Data(contentsOf: file)
        do {
            guard SyncDigest.of(bytes) == archive else { throw TemplateProblem("What was downloaded does not match its sync record.") }
            let snapshot = TemplateSnapshot(files: try TemplateArchive.files(in: bytes))
            memory.versions[winner.key] = try await library.check(snapshot, winner.template, hash).template.version
            return snapshot
        } catch let error where TemplateLibrary.isFault(error) {
            // It never gets better.
            memory.refused[winner.key] = TemplateLibrary.problem(error).message
            throw error
        }
    }
    /// Which version a change is: the template itself says it, and not the record. What was fetched for that is kept for this pass.
    private func versionOf(_ winner: Winner, _ memory: inout LibrarySyncMemory, _ fetched: inout [String: TemplateSnapshot]) async throws -> String {
        if let known = memory.versions[winner.key] { return known }
        fetched[winner.key] = try await fetch(winner, &memory)
        return memory.versions[winner.key] ?? ""
    }

    /// Stores the version here, or that there is none, after the archive it needs. nil if the library has another one by now. `name`: its ID here.
    private func send(_ id: String, _ name: String, _ hash: String?, _ revision: Int, _ scratch: URL) async throws -> Winner? {
        var state = TemplateOperation.State.removed
        if let hash {
            guard let files = try await library.files(of: name, hash) else { return nil }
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
        /// Makes this the remote of the library. After another one nothing is known of it: what was noted of it before is about a library that has changed since.
        mutating func join() throws {
            guard record.lastRemote != remote else { return }
            (record.lastRemote, record.remotes[remote]) = (remote, [:])
            try write()
        }
        mutating func write() throws {
            guard record != saved else { return }
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try record.encoded().write(to: file, options: .atomic)
            } catch { throw Ends(cause: error) }
            saved = record
        }
    }
}
