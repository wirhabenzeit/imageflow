import Foundation

/// A save that was written down before it began to replace files, and has not been crossed out.
///
/// The store's own record is `pending-save.json` in the book's state folder, for every save of several files. The journal of the same name of
/// the app before this one is read by `ImageFlowLegacyImport`, which finishes a save that app left.
package struct PendingSave: Sendable {
    package struct File: Sendable {
        package enum Content: Sendable { case keep, write(Data), remove }
        package let path: String
        /// SHA-256 of the file before and after the save; nil where there is no file. A digest, since what was there before
        /// may be anything, also a half-written file.
        let before: String?
        package let after: String?
        let content: Content
        /// The staging file it is exchanged with, which holds what was displaced.
        var slot: String?

        package init(path: String, before: String?, after: String?, content: Content, slot: String? = nil) {
            (self.path, self.before, self.after, self.content, self.slot) = (path, before, after, content, slot)
        }
    }

    package let path: String
    package let files: [File]
    let transaction: String
    /// The line that the app before this one adds to the book's history with such a save of its own.
    package var checkpoint: String?

    package static let name = "pending-save.json"
    package static let asidePrefix = "set-aside-save-"
    package static let maximumBytes = 256 << 20

    package init(path: String, files: [File], transaction: String, checkpoint: String? = nil) {
        (self.path, self.files, self.transaction, self.checkpoint) = (path, files, transaction, checkpoint)
    }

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

    package func forget() throws {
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

    package static func damaged(_ path: String) -> BookError {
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
}
