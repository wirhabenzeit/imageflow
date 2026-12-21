import Foundation

/// A save that was written down before it began to replace files, and has not been crossed out.
///
/// Two forms exist. A save of just the two manifests uses Electron's journal (`pending-save.json`, version 2), so that
/// Electron finishes it as well as this store does. Electron's form has no room for other files, so any other save of
/// several files uses `native-save.json`, which only this store reads.
struct PendingSave: Sendable {
    struct File: Sendable {
        enum Content: Sendable { case keep, write(Data), remove }
        let path: String
        /// SHA-256 of the file before and after the save; nil where there is no file.
        let before: String?
        let after: String?
        let content: Content
    }

    let path: String
    let isElectron: Bool
    let files: [File]
    let transaction: String
    /// The line Electron adds to the book's history with this save (journal version 3).
    let checkpoint: String?

    private static let electronName = "pending-save.json"
    private static let ownName = "native-save.json"
    private static let maximumBytes = 256 << 20

    // MARK: - Writing

    static func publish(_ changes: [FileChange], state: StateFolder) throws -> PendingSave {
        let transaction = BookFiles.newName()
        let electron = Set(changes.map(\.path)) == BookPath.manifests && changes.allSatisfy { $0.before != nil && $0.after != nil }
        let value: [String: Any]
        if electron {
            value = ["version": 2, "transaction": transaction, "manifests": Dictionary(uniqueKeysWithValues: changes.map {
                ($0.path, ["before": $0.before!.base64EncodedString(), "after": $0.after!.base64EncodedString()])
            })]
        } else {
            value = ["version": 1, "transaction": transaction, "files": changes.map { change -> [String: Any] in
                var file: [String: Any] = ["path": change.path]
                file["before"] = change.before.map(BookFiles.digest)
                file["after"] = change.after?.base64EncodedString()
                return file
            }]
        }
        let path = state.url.appendingPathComponent(electron ? electronName : ownName).path
        let staged = state.url.appendingPathComponent("native-save-\(transaction).tmp").path
        try BookFiles.writeDurably(try JSONSerialization.data(withJSONObject: value) + Data("\n".utf8), to: staged)
        // Never over another record. The state folder is on the startup disk, which has RENAME_EXCL.
        guard renamex_np(staged, path, UInt32(RENAME_EXCL)) == 0 else {
            let error = BookFiles.failure("Recording", path)
            unlink(staged)
            throw error
        }
        do { try BookFiles.syncDirectory(state.url.path) } catch {
            unlink(path)
            throw error
        }
        return PendingSave(path: path, isElectron: electron, files: [], transaction: transaction, checkpoint: nil)
    }

    func forget() throws {
        guard unlink(path) == 0 || errno == ENOENT else { throw BookFiles.failure("Removing", path) }
        try BookFiles.syncDirectory((path as NSString).deletingLastPathComponent)
    }

    /// Keeps a record that no longer applies, for whoever wants to look.
    func setAside() throws {
        let aside = (path as NSString).deletingLastPathComponent + "/native-save-set-aside-\(transaction).json"
        guard rename(path, aside) == 0 else { throw BookFiles.failure("Setting aside", path) }
    }

    /// The files are in place: adds the history line Electron promised, once, and crosses the save out.
    func finish(folder: String, state: StateFolder) throws {
        if let checkpoint {
            try SaveLedger(state: state, legacyFolder: folder + "/.imageflow/history").append(checkpoint, transaction: transaction)
        }
        try forget()
    }

    // MARK: - Reading

    /// In the state folder, or for Electron's also where releases before ADR 0010 kept it, inside the book.
    static func find(folder: String, state: StateFolder?) throws -> PendingSave? {
        var places: [(String, Bool)] = []
        if let state {
            places.append((state.url.appendingPathComponent(electronName).path, true))
            places.append((state.url.appendingPathComponent(ownName).path, false))
        }
        let legacy = folder + "/.imageflow/persistence"
        if let info = try BookFiles.infoIfPresent(legacy), BookFiles.isDirectory(info) { places.append((legacy + "/" + electronName, true)) }
        for (path, electron) in places {
            let bytes: Data
            do { bytes = try BookFiles.read(path, maximum: maximumBytes) } catch where BookFiles.isMissing(error) { continue }
            guard let save = electron ? readElectron(bytes, path) : readOwn(bytes, path) else {
                throw BookError.interruptedSave("The record of an interrupted save is damaged or of an unknown version. "
                    + "Preserve \(path) before repairing this book.")
            }
            return save
        }
        return nil
    }

    private static func readOwn(_ bytes: Data, _ path: String) -> PendingSave? {
        guard let value = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any], value["version"] as? Int == 1,
              let transaction = value["transaction"] as? String, UUID(uuidString: transaction) != nil,
              let entries = value["files"] as? [[String: Any]] else { return nil }
        var files: [File] = []
        for entry in entries {
            guard let name = entry["path"] as? String, BookPath.isDocument(name) else { return nil }
            var after: Data?
            if let text = entry["after"] as? String {
                guard let data = Data(base64Encoded: text) else { return nil }
                after = data
            }
            files.append(File(path: name, before: entry["before"] as? String, after: after.map(BookFiles.digest),
                              content: after.map { .write($0) } ?? .remove))
        }
        return PendingSave(path: path, isElectron: false, files: files, transaction: transaction, checkpoint: nil)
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
        return PendingSave(path: path, isElectron: true, files: files, transaction: transaction, checkpoint: checkpoint)
    }

    private static func manifest(_ text: String?) -> Data? {
        guard let text, let data = Data(base64Encoded: text), data.count <= BookPath.maximumSize(BookPath.project),
              (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { return nil }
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
        (try? JSONSerialization.jsonObject(with: line) as? [String: Any])?["checkpoint"] as? String
    }

    func append(_ line: String, transaction: String) throws {
        let folder = state.url.appendingPathComponent("history").path
        if mkdir(folder, 0o700) != 0 && errno != EEXIST { throw BookFiles.failure("Creating", folder) }
        guard BookFiles.isDirectory(try BookFiles.info(folder)) else { throw BookFiles.failure("Opening", folder, ENOTDIR) }
        let path = folder + "/ledger.jsonl"
        let file = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw BookFiles.failure("Opening", path) }
        defer { Darwin.close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, BookFiles.isRegular(info) else { throw BookFiles.failure("Reading", path, EFTYPE) }

        let record = Data((line + "\n").utf8)
        var addition = record
        var end = info.st_size
        if end == 0 {
            // The first line here would hide the history an older release kept inside the book.
            if let legacy = try? BookFiles.read(legacyFolder + "/ledger.jsonl", maximum: 4 << 20), legacy.last == 0x0a { addition = legacy + record }
        } else {
            var tail = Data(count: Int(min(end, 256 << 10)))
            let start = end - off_t(tail.count)
            let read = tail.withUnsafeMutableBytes { pread(file, $0.baseAddress!, $0.count, start) }
            guard read == tail.count else { throw BookFiles.failure("Reading", path) }
            if tail.last == 0x0a {
                let last = tail.dropLast().split(separator: 0x0a).last.map { Data($0) }
                if let last, Self.checkpoint(of: last) == transaction { return }
            } else {
                // The save died while adding this very line, or some other line was cut, which is closed as unreadable.
                let fragment = Data(tail[(tail.lastIndex(of: 0x0a).map { $0 + 1 } ?? 0)...])
                if record.starts(with: fragment) { end -= off_t(fragment.count) } else { addition = Data("\n".utf8) + record }
            }
        }
        guard ftruncate(file, end) == 0, lseek(file, end, SEEK_SET) == end else { throw BookFiles.failure("Writing", path) }
        try BookFiles.write(addition, to: file, path)
        try BookFiles.sync(file, path)
        try BookFiles.syncDirectory(folder)
    }
}
