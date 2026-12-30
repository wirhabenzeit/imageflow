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

    /// The history of saves; releases before ADR 0010 kept it inside the book, where it can still be read after the rest was taken.
    func ledger(of folder: String?) throws -> Data? {
        if try !isTaken, let bytes = try state?.bytes("history/ledger.jsonl") { return bytes }
        return try folder.flatMap(BookFormat.earlyFolder).flatMap { try StateFolder(existing: URL(fileURLWithPath: $0 + "/history")) }?.bytes("ledger.jsonl")
    }
}
