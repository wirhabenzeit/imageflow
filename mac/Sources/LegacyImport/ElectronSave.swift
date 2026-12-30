import Foundation
import ImageFlowBook

/// Electron's journal of a save (`pending-save.json`): only read, and a save that it left unfinished is finished.
extension PendingSave {
    /// In Electron's state folder, or where releases before ADR 0010 kept it, inside the book.
    static func findElectron(folder: String, state: StateFolder?) throws -> PendingSave? {
        var places = state.map { [$0.path + "/" + name] } ?? []
        if let legacy = BookFormat.earlyFolder(in: folder).map({ $0 + "/persistence" }), let info = try BookFiles.infoIfPresent(legacy), BookFiles.isDirectory(info) { places.append(legacy + "/" + name) }
        for path in places {
            let bytes: Data
            do { bytes = try BookFiles.read(path, maximum: maximumBytes) } catch where BookFiles.isMissing(error) { continue }
            guard let save = readElectron(bytes, path) else { throw damaged(path) }
            return save
        }
        return nil
    }

    /// Finishes what Electron left, as Electron would, with the history line it promised.
    static func finishElectron(folder: String, state: StateFolder?, probe: @escaping @Sendable (SaveStep) throws -> Void) throws {
        while let pending = try findElectron(folder: folder, state: state) {
            let saver = BookSaver(folder: folder, state: nil, probe: probe)
            let foreign = try saver.bring(pending)
            guard foreign.isEmpty else {
                throw BookError.interruptedSave("\(foreign.joined(separator: " and ")) changed outside ImageFlow during an interrupted save. "
                    + "Preserve \(pending.path) and restore the file to its recorded original or saved bytes before reopening.")
            }
            try saver.flush(pending.files.map(\.path))
            if let checkpoint = pending.checkpoint, let state {
                try SaveLedger(state: state, legacyFolder: BookFormat.earlyFolder(in: folder).map { $0 + "/history" }).append([checkpoint])
            }
            try pending.forget()
        }
    }

    /// `journalSchema` in desktop/persistence.ts, versions 1 to 3.
    private static func readElectron(_ bytes: Data, _ path: String) -> PendingSave? {
        guard let value = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let version = value["version"] as? Int, (1...3).contains(version),
              let transaction = value["transaction"] as? String, UUID(uuidString: transaction) != nil,
              let manifests = value["manifests"] as? [String: [String: String]], Set(manifests.keys) == BookPath.manifests,
              Set(value.keys) == Set(["version", "transaction", "manifests"] + (version == 3 ? ["checkpoint"] : [])) else { return nil }
        var files: [File] = []
        for (name, entry) in manifests {
            if version > 1, Set(entry.keys) == ["sha256"], let digest = entry["sha256"] {
                files.append(File(path: name, before: digest, after: digest, content: .keep))
            } else if Set(entry.keys) == ["before", "after"], let before = manifest(entry["before"]), let after = manifest(entry["after"]) {
                files.append(File(path: name, before: BookFiles.digest(before), after: BookFiles.digest(after), content: .write(after)))
            } else {
                return nil
            }
        }
        let checkpoint = value["checkpoint"] as? String
        if version == 3 { guard let checkpoint, SaveLedger.checkpoint(of: Data(checkpoint.utf8)) == transaction else { return nil } }
        return PendingSave(path: path, files: files, transaction: transaction, checkpoint: checkpoint)
    }

    private static func manifest(_ text: String?) -> Data? {
        guard let text, let data = Data(base64Encoded: text), data.count <= BookPath.maximumSize(BookPath.project),
              JSONObject(data) != nil else { return nil }
        return data
    }
}
