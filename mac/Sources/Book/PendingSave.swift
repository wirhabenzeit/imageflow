import Foundation

/// A save that was written down before it began to replace files, and has not been crossed out.
///
/// The store's own record is `pending-save.json` in the book's state folder, for every save of several files. Electron's
/// journal of the same name is only read: a save that Electron left unfinished is finished when the book is opened.
struct PendingSave: Sendable {
    struct File: Sendable {
        enum Content: Sendable { case keep, write(Data), remove }
        let path: String
        /// SHA-256 of the file before and after the save; nil where there is no file. A digest, since what was there before
        /// may be anything, also a half-written file.
        let before: String?
        let after: String?
        let content: Content
        /// The staging file it is exchanged with, which holds what was displaced.
        var slot: String?
    }

    let path: String
    let files: [File]
    let transaction: String
    /// The line Electron adds to the book's history with this save (journal version 3).
    var checkpoint: String?

    static let name = "pending-save.json"
    static let asidePrefix = "set-aside-save-"
    private static let maximumBytes = 256 << 20

    // MARK: - Writing

    static func publish(_ changes: [FileChange], slots: [String: String], state: StateFolder,
                        probe: (SaveStep) throws -> Void = { _ in }) throws -> PendingSave {
        let transaction = BookFiles.newName()
        let value: [String: Any] = ["version": 1, "transaction": transaction, "files": changes.map { change -> [String: Any] in
            var file: [String: Any] = ["path": change.path]
            file["before"] = change.before.map(BookFiles.digest)
            if change.after == change.before { file["keep"] = true; return file }
            file["after"] = change.after?.base64EncodedString()
            file["slot"] = slots[change.path].map { ($0 as NSString).lastPathComponent }
            return file
        }]
        let path = state.path + "/" + name
        let staged = state.path + "/pending-save-\(transaction).tmp"
        try BookFiles.writeDurably(try JSONSerialization.data(withJSONObject: value) + Data("\n".utf8), to: staged)
        do { try probe(.recording) } catch {
            BookFiles.remove(staged)
            throw error
        }
        // Never over another record.
        let code: Int32
        do { code = try BookFiles.move(staged, path, UInt32(RENAME_EXCL)) } catch {
            BookFiles.remove(staged)
            // It may be there, and would do later what is given up now.
            guard BookFiles.remove(path) else { throw BookError.saveInterrupted(error.localizedDescription) }
            throw error
        }
        guard code == 0 else {
            BookFiles.remove(staged)
            throw BookFiles.failure("Recording", path, code)
        }
        do { try BookFiles.syncDirectory(state.path) } catch {
            // Nothing was replaced yet, but a record that stays would do so later.
            guard BookFiles.remove(path) else { throw BookError.saveInterrupted(error.localizedDescription) }
            throw error
        }
        return PendingSave(path: path, files: [], transaction: transaction)
    }

    func forget() throws {
        guard BookFiles.remove(path) else { throw BookFiles.failure("Removing", path) }
        try BookFiles.syncDirectory((path as NSString).deletingLastPathComponent)
    }

    /// Keeps a record that no longer applies, for whoever wants to look. Returns where it is once its folder is at `place`.
    func setAside(for place: String? = nil) throws -> URL {
        let folder = (path as NSString).deletingLastPathComponent, name = "/" + Self.asidePrefix + "\(transaction).json"
        let code = try BookFiles.move(path, folder + name)
        guard code == 0 else { throw BookFiles.failure("Setting aside", path, code) }
        return URL(fileURLWithPath: (place ?? folder) + name)
    }

    /// Records that a crash cut short, which hold a copy of the book's text.
    static func sweep(_ state: StateFolder) throws {
        for name in try BookFiles.names(in: state.path) where name.hasSuffix(".tmp") && (name.hasPrefix("pending-save-") || name.hasPrefix(BookHome.name)) {
            BookFiles.remove(state.path + "/" + name)
        }
    }

    // MARK: - Reading

    static func find(state: StateFolder) throws -> PendingSave? {
        let path = state.path + "/" + name
        guard let bytes = try state.bytes(name) else { return nil }
        guard let save = readOwn(bytes, path) else { throw damaged(path) }
        return save
    }

    private static func damaged(_ path: String) -> BookError {
        .interruptedSave("The record of an interrupted save is damaged or of an unknown version. Preserve \(path) before repairing this book.")
    }

    private static func readOwn(_ bytes: Data, _ path: String) -> PendingSave? {
        guard let value = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any], value["version"] as? Int == 1,
              let transaction = value["transaction"] as? String, UUID(uuidString: transaction) != nil,
              let entries = value["files"] as? [[String: Any]] else { return nil }
        var files: [File] = []
        for entry in entries {
            guard let name = entry["path"] as? String, BookPath.isDocument(name) else { return nil }
            if entry["keep"] as? Bool == true {
                files.append(File(path: name, before: entry["before"] as? String, after: entry["before"] as? String, content: .keep))
                continue
            }
            var after: Data?
            if let text = entry["after"] as? String {
                guard let data = Data(base64Encoded: text) else { return nil }
                after = data
            }
            let slot = entry["slot"] as? String
            guard slot.map(BookPath.isStaging) != false else { return nil }
            files.append(File(path: name, before: entry["before"] as? String, after: after.map(BookFiles.digest),
                              content: after.map { .write($0) } ?? .remove, slot: slot))
        }
        return PendingSave(path: path, files: files, transaction: transaction)
    }

    // MARK: - Electron's

    /// In Electron's state folder, or where releases before ADR 0010 kept it, inside the book.
    static func findElectron(folder: String, state: StateFolder?) throws -> PendingSave? {
        var places = state.map { [$0.path + "/" + name] } ?? []
        let legacy = folder + "/.imageflow/persistence"
        if let info = try BookFiles.infoIfPresent(legacy), BookFiles.isDirectory(info) { places.append(legacy + "/" + name) }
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
                try SaveLedger(state: state, legacyFolder: folder + "/.imageflow/history").append(checkpoint, transaction: pending.transaction)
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

/// Electron's history of a book's saves (`history/ledger.jsonl` in the state folder), one JSON line each. This store
/// writes none of its own, and only adds the line of an Electron save it finishes: an agent that asks again for a change
/// it got no answer to is told from there that the change was made.
struct SaveLedger {
    let state: StateFolder
    let legacyFolder: String

    static func checkpoint(of line: Data) -> String? {
        JSONObject(line)?.string("checkpoint")
    }

    func append(_ line: String, transaction: String) throws {
        let folder = state.path + "/history"
        try BookFiles.makeFolder(folder, mode: 0o700)
        guard BookFiles.isDirectory(try BookFiles.info(folder)) else { throw BookFiles.failure("Opening", folder, ENOTDIR) }
        let path = folder + "/ledger.jsonl"
        let file = try BookFiles.opened(path, O_RDWR | O_CREAT | O_NOFOLLOW, mode: 0o600)
        defer { Darwin.close(file) }
        let info = try BookFiles.info(of: file, path)
        guard BookFiles.isRegular(info) else { throw BookFiles.failure("Reading", path, EFTYPE) }

        let record = Data((line + "\n").utf8)
        var addition = record
        var end = info.st_size
        if end == 0 {
            // The first line here would hide the history an older release kept inside the book.
            if let legacy = try BookFiles.answer({ try BookFiles.read(legacyFolder + "/ledger.jsonl", maximum: 4 << 20) }), legacy.last == 0x0a { addition = legacy + record }
        } else {
            var tail = Data(count: Int(min(end, 256 << 10)))
            let start = end - off_t(tail.count)
            guard try BookFiles.fill(&tail, from: file, at: start, path) == tail.count else { throw BookFiles.failure("Reading", path, EAGAIN) }
            if tail.last == 0x0a {
                let last = tail.dropLast().split(separator: 0x0a).last.map { Data($0) }
                if let last, Self.checkpoint(of: last) == transaction { return }
            } else {
                // The save died while adding this very line, or some other line was cut, which is closed as unreadable.
                let fragment = Data(tail[(tail.lastIndex(of: 0x0a).map { $0 + 1 } ?? 0)...])
                if record.starts(with: fragment) { end -= off_t(fragment.count) } else { addition = Data("\n".utf8) + record }
            }
        }
        guard BookFiles.call(.write, path, { ftruncate(file, end) == 0 && lseek(file, end, SEEK_SET) == end }) else { throw BookFiles.failure("Writing", path) }
        try BookFiles.write(addition, to: file, path)
        try BookFiles.sync(file, path)
        try BookFiles.syncDirectory(folder)
    }
}
