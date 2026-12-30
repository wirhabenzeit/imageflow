import Foundation

/// One line of the history of saves: that an edit, or a step of Undo, was made, and what it left. It says which contents the manifests had, not what was in them.
public struct BookCheckpoint: Sendable {
    /// Who asked for the edit.
    public enum Origin: Sendable {
        case app
        /// An agent. `record` is the JSON object that the line has under `mcp`: which request it was and what it did. `label`: what the history calls it, if Undo calls it
        /// something else.
        case agent(record: Data, label: String? = nil)
    }
    /// A UUID.
    let id = UUID().uuidString.lowercased()
    /// Whether the edit is on disk.
    var isSaved = false
    private let time = Date()
    private let label: String, origin: Origin
    private let before: [String], after: [String]

    /// `label` is cut to 160 UTF-16 code units, the most that a line of the ledger has room for, and is whole characters.
    /// `digest` is of a file: only that is kept of the book, so that lines may wait.
    init(_ label: String, _ origin: Origin, before: BookSnapshot, after: BookSnapshot, digest: (Data) -> String) {
        var label = String(label.prefix(160))
        if case .agent(_, let own?) = origin { label = own }
        while label.utf16.count > 160 { label.removeLast() }
        (self.label, self.origin) = (label, origin)
        (self.before, self.after) = ([before.project, before.photos].map(digest), [after.project, after.photos].map(digest))
    }

    /// As `checkpointRecordSchema` of desktop/persistence.ts has them.
    static func lines(_ checkpoints: [BookCheckpoint]) throws -> [String] {
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return try checkpoints.map { one in
            let manifests = zip([BookPath.project, BookPath.photos], zip(one.before, one.after)).map { name, digests in
                "\"\(name)\":{\"before\":\"\(digests.0)\",\"after\":\"\(digests.1)\"}"
            }
            let label = String(decoding: try JSONSerialization.data(withJSONObject: one.label, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
            var line = "{\"version\":1,\"checkpoint\":\"\(one.id)\",\"time\":\"\(clock.string(from: one.time))\",\"origin\":"
            var record = ""
            if case .agent(let bytes, _) = one.origin { record = ",\"mcp\":" + String(decoding: bytes, as: UTF8.self) }
            line += record.isEmpty ? "\"app\"" : "\"mcp\""
            return line + ",\"label\":\(label),\"manifests\":{\(manifests.joined(separator: ","))}\(record)}"
        }
    }
}

/// The history of saves of a book on this Mac, and what the manifests on disk are now.
public struct SavedHistory: Sendable {
    /// One JSON object in each, the oldest first (`checkpointRecordSchema`). Electron's are among them.
    public let lines: Data
    /// The SHA-256 of each manifest on disk; nil for one that cannot be read.
    public let project: String?, photos: String?
}

/// The file with the history of a book's saves, in its state folder: `history/ledger.jsonl`, in Electron's format, whose lines it goes on from.
package struct SaveLedger {
    static let name = "history/ledger.jsonl"
    /// `ledgerLimits`: when it would become larger than the first, the newest lines that fit into the second stay.
    static let maximumSize = 4 << 20, keptSize = 2 << 20
    let state: StateFolder
    /// Where an early release kept it inside the book.
    let legacyFolder: String?

    package init(state: StateFolder, legacyFolder: String?) { (self.state, self.legacyFolder) = (state, legacyFolder) }

    package static func checkpoint(of line: Data) -> String? {
        JSONObject(line)?.string("checkpoint")
    }

    /// Adds lines, all or none. Those up to the one that is the last already, because an earlier attempt was not known to have succeeded, are not added again.
    package func append(_ lines: [String]) throws {
        var lines = lines
        let folder = state.path + "/history", path = state.path + "/" + Self.name
        try BookFiles.makeFolder(folder, mode: 0o700)
        guard BookFiles.isDirectory(try BookFiles.info(folder)) else { throw BookFiles.failure("Opening", folder, ENOTDIR) }
        let file = try BookFiles.opened(path, O_RDWR | O_CREAT | O_NOFOLLOW, mode: 0o600)
        defer { Darwin.close(file) }
        let info = try BookFiles.info(of: file, path)
        guard BookFiles.isRegular(info) else { throw BookFiles.failure("Reading", path, EFTYPE) }

        func bytes() -> Data { Data(lines.map { $0 + "\n" }.joined().utf8) }
        var addition = bytes()
        var end = info.st_size
        if end == 0 {
            // The first line here would hide the history an older release kept inside the book.
            if let legacyFolder, let legacy = try BookFiles.answer({ try BookFiles.read(legacyFolder + "/ledger.jsonl", maximum: Self.maximumSize) }), legacy.last == 0x0a { addition = legacy + addition }
        } else {
            var tail = Data(count: Int(min(end, 256 << 10)))
            let start = end - off_t(tail.count)
            guard try BookFiles.fill(&tail, from: file, at: start, path) == tail.count else { throw BookFiles.failure("Reading", path, EAGAIN) }
            let fragment = Data(tail[(tail.lastIndex(of: 0x0a).map { $0 + 1 } ?? 0)...])
            let last = tail.dropLast(fragment.count + 1).split(separator: 0x0a).last.map { Data($0) }
            if let last, let id = Self.checkpoint(of: last), let known = lines.lastIndex(where: { Self.checkpoint(of: Data($0.utf8)) == id }) {
                lines.removeFirst(known + 1)
                if lines.isEmpty && fragment.isEmpty { return }
                addition = bytes()
            }
            // The save died while adding this very line, or some other line was cut, which is closed as unreadable.
            if addition.starts(with: fragment) { end -= off_t(fragment.count) } else { addition = Data("\n".utf8) + addition }
        }
        if Int(end) + addition.count > Self.maximumSize { return try rewrite(file, path, end, addition) }
        do {
            guard BookFiles.call(.write, path, { ftruncate(file, end) == 0 && lseek(file, end, SEEK_SET) == end }) else { throw BookFiles.failure("Writing", path) }
            try BookFiles.write(addition, to: file, path)
            try BookFiles.sync(file, path)
        } catch {
            // Half of it would be there twice after the next attempt.
            _ = ftruncate(file, end)
            throw error
        }
        // The lines are there. At worst a crash takes a file that was new with it, as one between the save and its line does.
        try? BookFiles.syncDirectory(folder)
    }

    /// Puts a new file with the newest lines in the place of the old one, so that a crash leaves one or the other.
    private func rewrite(_ file: Int32, _ path: String, _ end: off_t, _ addition: Data) throws {
        var old = Data(count: Int(min(end, off_t(Self.maximumSize))))
        guard try BookFiles.fill(&old, from: file, at: end - off_t(old.count), path) == old.count else { throw BookFiles.failure("Reading", path, EAGAIN) }
        let all = old + addition
        var kept = Data(all.suffix(Self.keptSize))
        // One that the cut goes through is dropped.
        if kept.count < all.count, all[all.count - kept.count - 1] != 0x0a, let first = kept.firstIndex(of: 0x0a) { kept = Data(kept[(first + 1)...]) }
        _ = try BookFiles.replace(path, with: kept)
    }
}
