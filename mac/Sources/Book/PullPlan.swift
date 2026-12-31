import CryptoKit
import Foundation
import ImageFlowBookCore

/// What taking in a synced version does to the book folder, written down before the first file changes.
///
/// Two files in `<state>/sync/` make the record, and one in the book folder says that there is one (`PullSign`):
/// - `sync.json` gets the member `pull`, exactly as Electron writes it (`syncStateSchema`, desktop/sync-pull.ts). It is **the marker**: from the instant it
///   is there the pull is only ever finished, never taken back.
/// - `pull-plan.json`, this value, lies there before the marker. It names the marker by its SHA-256 (as `sync-marks.json` names its record), so a plan
///   left by an attempt that never got to its marker counts for nothing, and neither does it for a marker that Electron wrote.
///
/// `sync/staged/<sha256>` has the bytes of every `after`, the manifests' too. So the plan is finished without the document core and without the remote.
package struct PullPlan: Codable, Sendable {
    package struct File: Codable, Sendable {
        package let path: String
        /// SHA-256 of the file in the version the pull began with; nil where that had none.
        let before: String?
        /// And in the new version; nil for one that goes.
        package let after: String?
        /// The name in the book folder that what is displaced has until it is looked at. Never swept.
        let aside: String

        package init(path: String, before: String?, after: String?, aside: String) { (self.path, self.before, self.after, self.aside) = (path, before, after, aside) }
    }
    var version = 1
    /// SHA-256 of the bytes of `pull` in `sync.json`.
    package let marker: String
    /// In `template/` and `files/`, and stale originals in `photos/`, which only go.
    let resources: [File]
    /// Texts, and both manifests if one changes: a version of one never lies beside a version of the other that nobody has seen.
    let documents: [File]
    let facts: [String: Data?]
    let synced: SyncedRecord

    package init(marker: String, resources: [File], documents: [File], facts: [String: Data?], synced: SyncedRecord) {
        (self.marker, self.resources, self.documents, self.facts, self.synced) = (marker, resources, documents, facts, synced)
    }

    static let endedName = "sync/pull-ended.json"
    package static let name = "sync/pull-plan.json", recordName = "sync/sync.json", marksName = "sync/sync-marks.json", stagedName = "sync/staged"

    package static func isDigest(_ text: String) -> Bool { text.utf8.count == 64 && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) } }

    /// Whether a version may have a file there: inside `texts/`, `files/` or `template/`, under a name that counts as part of a book.
    package static func isContent(_ path: String) -> Bool {
        if BookPath.manifests.contains(path) { return false }
        return BookPath.isDocument(path) || isPath(path, in: ["template", "files"])
    }
    package static func isOriginal(_ path: String) -> Bool { isPath(path, in: ["photos"]) }
    private static func isPath(_ path: String, in folders: [String]) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1, folders.contains(parts[0]), !path.contains("\0"), !path.contains("\\") else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !BookPath.ignores($0) }
    }

    // MARK: - On disk

    /// The plan of the pull that is marked in `state`; nil when none is, or when the marker is not one of ours. `record`: where `sync.json` is, if that is Electron's.
    package static func marked(in state: StateFolder, record: StateFolder? = nil) throws -> PullPlan? {
        guard let marker = try marker(in: record ?? state), let plan = try kept(in: state), plan.marker == marker else { return nil }
        // It says which files are replaced, so nothing in it is taken on trust.
        let isSound = plan.resources.allSatisfy { (isContent($0.path) && !BookPath.isDocument($0.path)) || (isOriginal($0.path) && $0.after == nil) }
            && plan.documents.allSatisfy { BookPath.isDocument($0.path) && ($0.after != nil || !BookPath.manifests.contains($0.path)) }
            && (plan.resources + plan.documents).allSatisfy { $0.after.map(isDigest) != false && BookPath.isKept($0.aside) }
        return isSound ? plan : nil
    }
    /// The plan, whether its pull is marked or not.
    package static func kept(in state: StateFolder) throws -> PullPlan? {
        guard let bytes = try state.bytes(name), let plan = try? JSONDecoder().decode(PullPlan.self, from: bytes), plan.version == 1 else { return nil }
        return plan
    }
    /// SHA-256 of the marker in `sync.json`.
    package static func marker(in state: StateFolder) throws -> String? {
        try state.bytes(recordName).flatMap(JSONObject.init)?.values["pull"].map(BookFiles.digest)
    }

    /// The markers of the last pulls that have ended here, the latest last. A sign in the book folder that names one was left over, or came back.
    /// One that was given up has `givenUp` before it: the book is then what the pull had made of it.
    package static func ended(in state: StateFolder) throws -> [String] {
        try state.bytes(endedName).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }
    package static let givenUp = "given up: "
    package static func noteEnded(_ marker: String, in state: StateFolder) throws {
        let known = try ended(in: state)
        guard known.last != marker else { return }
        try replaceDurably(state, endedName, with: try JSONEncoder().encode(Array((known.filter { $0 != marker } + [marker]).suffix(32))))
    }

    /// Everything the disk must have before the marker may say that the pull goes on.
    package func write(to state: StateFolder) throws {
        try Self.replaceDurably(state, Self.name, with: try Self.encoder.encode(self))
    }

    /// The marker as Electron writes it.
    package static func marker(of version: StagedVersion, templateChanged: Bool) throws -> Data {
        struct Pull: Encodable {
            let targetCommit: String, previousCommit: String?, stateDigest: String, bookStateRevision: String, templateChanged: Bool
            let staleOriginals: [String: String], keepLocal: [String], localDigests: [String: String], localKeys: [String: String]
        }
        let record = version.record
        return try encoder.encode(Pull(targetCommit: record.commitId, previousCommit: version.previousCommit, stateDigest: record.stateDigest,
                                       bookStateRevision: record.bookStateRevision, templateChanged: templateChanged, staleOriginals: version.staleOriginals,
                                       keepLocal: version.keepLocal, localDigests: record.localDigests, localKeys: record.localKeys))
    }

    /// Marks the pull in `sync.json`. Everything else in it stays as it is.
    static func mark(_ marker: Data, in state: StateFolder) throws {
        try replaceDurably(state, recordName, with: try changing(state.bytes(recordName), setting: ("pull", marker), removing: []))
    }

    /// Records the version as last synced and takes the marker away, in one step.
    func conclude(in state: StateFolder) throws { try Self.store(synced, removing: ["pull", "abandoned"], in: state) }

    /// Records a version as last synced, and takes these members away.
    static func store(_ synced: SyncedRecord, removing gone: Set<String>, in state: StateFolder) throws {
        // Without `localProps`, which Electron refuses here.
        let encoded = object(JSONObject(try encoder.encode(synced))!.ordered.filter { $0.key != "localProps" })
        try store(changing(state.bytes(recordName), setting: ("lastSynced", encoded), removing: gone), marks: synced.localProps, in: state)
    }
    /// The record, and the marks that belong to it.
    static func store(_ record: Data, marks: [String: String], in state: StateFolder) throws {
        // First, and naming the record that follows: after a crash in between it counts for nothing, and the pull is concluded again.
        if !marks.isEmpty { try replaceDurably(state, marksName, with: try encoder.encode(Marks(version: 1, record: BookFiles.digest(record), lastSynced: marks))) }
        try replaceDurably(state, recordName, with: record)
        if marks.isEmpty { BookFiles.remove(state.path + "/" + marksName) }
    }
    private struct Marks: Codable { let version: Int, record: String, lastSynced: [String: String]? }
    /// The marks of the last synced version, if the file belongs to this `sync.json`.
    static func marks(of record: Data?, in state: StateFolder) -> [String: String] {
        guard let record, let bytes = try? state.bytes(marksName), let marks = try? JSONDecoder().decode(Marks.self, from: bytes),
              marks.version == 1, marks.record == BookFiles.digest(record), let own = marks.lastSynced, own.values.allSatisfy(isDigest) else { return [:] }
        return own
    }

    /// Gives the pull up, in one step: the record has no `pull` and no `lastSynced` any more, and `trace` says why. The rest stays.
    package static func abandon(_ trace: Data, in state: StateFolder) throws {
        try replaceDurably(state, recordName, with: try changing(state.bytes(recordName), setting: ("abandoned", trace), removing: ["pull", "lastSynced"]))
        // It names the record before, so it counts for nothing.
        BookFiles.remove(state.path + "/" + marksName)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    /// `sync.json` with one member set and others gone; what else is in it stays byte for byte. nil: a new one.
    static func changing(_ file: Data?, setting member: (key: String, value: Data), removing gone: Set<String>) throws -> Data {
        guard let record = JSONObject(file ?? Data("{\"version\":1}".utf8)) else {
            throw BookError.unreadable(file: "sync.json", reason: "This book’s sync record is damaged.")
        }
        guard record.number("version") == 1 else {
            throw BookError.unreadable(file: "sync.json", reason: "A newer version of ImageFlow wrote this book’s sync record.")
        }
        var members = record.ordered.filter { !gone.contains($0.key) }
        if let at = members.firstIndex(where: { $0.key == member.key }) { members[at].value = member.value } else { members.append(member) }
        return object(members) + Data("\n".utf8)
    }
    static func object(_ members: [(key: String, value: Data)]) -> Data {
        var out = Data("{".utf8)
        for (index, member) in members.enumerated() {
            if index > 0 { out += Data(",".utf8) }
            out += JSONObject.quoted(member.key)
            out += Data(":".utf8)
            out += member.value
        }
        return out + Data("}".utf8)
    }

    /// The disk has the new file when this returns. When it throws, there is the old one or the new one.
    static func replaceDurably(_ state: StateFolder, _ name: String, with bytes: Data) throws {
        let path = state.path + "/" + name, folder = (path as NSString).deletingLastPathComponent
        try BookFiles.makeFolder(folder, mode: 0o700)
        let staged = folder + "/sync-" + BookFiles.newName() + ".tmp"
        try BookFiles.writeDurably(bytes, to: staged)
        do {
            let code = try BookFiles.move(staged, path)
            guard code == 0 else { throw BookFiles.failure("Replacing", path, code) }
        } catch {
            BookFiles.remove(staged)
            throw error
        }
        try BookFiles.syncDirectory(folder)
    }
}

extension BookPath {
    /// A name as `kept()` makes it, always the same for the same digest.
    package static func kept(as digest: String) -> String {
        let hex = Array(digest)
        let parts = [hex[0..<8], hex[8..<12], hex[12..<16], hex[16..<20], hex[20..<32]].map { String($0) }
        return ".imageflow-write-kept-" + parts.joined(separator: "-") + ".tmp"
    }
    static func isKept(_ name: String) -> Bool {
        name.range(of: #"^\.imageflow-write-kept-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.tmp$"#, options: .regularExpression) != nil
    }
}

/// The files that a snapshot of the book counts, as they are on disk at one time (`captureBookState`, desktop/revisions.ts).
package struct BookContent: Sendable {
    /// By path: the texts and files that the book has in its folder, and every file of the template.
    package private(set) var files: [String: FileReading] = [:], template: [String: FileReading] = [:]
    /// Of each of them, and of the manifests, when it was read; nil for one that was not there.
    private var stamps: [String: FileStamp?] = [:]

    var digests: [String: String] {
        files.merging(template) { one, _ in one }.compactMapValues { if case .digest(let digest) = $0 { return digest } else { return nil } }
    }

    package static func read(_ root: String, owned: [String]) throws -> BookContent {
        var content = BookContent()
        let real = try BookFiles.realPath(root)
        for path in owned {
            // One that leads out of the book, or whose name the store cannot use, is not known: that stops everything.
            guard PullPlan.isContent(path) else { content.files[path] = .unreadable; continue }
            content.files[path] = try reading(root, real, path)
        }
        for path in try templateFiles(root) { content.template[path] = try reading(root, real, path) }
        content.stamps = try stamps(root, Array(content.files.keys) + Array(content.template.keys))
        return content
    }

    /// Whether no file has changed, come or gone since. Reads none of them.
    func isAsRead(in root: String) throws -> Bool {
        let template = try Self.templateFiles(root)
        guard Set(template) == Set(self.template.keys) else { return false }
        return try Self.stamps(root, Array(files.keys) + template) == stamps
    }

    private static func stamps(_ root: String, _ paths: [String]) throws -> [String: FileStamp?] {
        var stamps: [String: FileStamp?] = [:]
        for path in paths + BookPath.manifests { stamps[path] = .some(try BookFiles.infoIfPresent(root + "/" + path, following: true).map(FileStamp.init)) }
        return stamps
    }

    /// Follows links to folders inside the book, as Electron does; each folder once.
    private static func templateFiles(_ root: String) throws -> [String] {
        var found: [String] = [], visited: Set<UInt64> = []
        func walk(_ path: String) throws {
            guard let info = try BookFiles.infoIfPresent(root + "/" + path, following: true) else {
                if path != "template" { found.append(path) }
                return
            }
            guard BookFiles.isDirectory(info) else { return found.append(path) }
            guard visited.insert(info.st_ino).inserted else { return }
            for name in try BookFiles.entries(of: root + "/" + path) where !BookPath.ignores(name) { try walk(path + "/" + name) }
        }
        try walk("template")
        return found
    }

    private static func reading(_ root: String, _ real: String, _ path: String) throws -> FileReading {
        let place = root + "/" + path
        guard let own = try BookFiles.infoIfPresent(place) else { return .missing }
        guard let info = try BookFiles.infoIfPresent(place, following: true) else { return own.st_mode & S_IFMT == S_IFLNK ? .danglingLink : .missing }
        let actual = try BookFiles.realPath(place)
        guard actual.hasPrefix(real + "/"), BookFiles.isRegular(info), info.st_size <= maximumSize(path) else { return .unreadable }
        do { return .digest(try digest(of: actual)) } catch where !BookFiles.isTransient(error) && !BookFiles.isMissing(error) { return .unreadable }
    }

    /// `ownedFileLimits` of desktop/revisions.ts: a book with a larger one does not sync.
    static func maximumSize(_ path: String) -> Int64 {
        if path.hasPrefix("files/") { return 20 << 20 }
        return BookPath.isDocument(path) ? Int64(BookPath.maximumSize(path)) : .max
    }

    /// SHA-256 of a plain file, not through a link, and only if nobody wrote to it meanwhile.
    package static func digest(of path: String) throws -> String {
        for _ in 0..<5 {
            let file = try BookFiles.opened(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            defer { Darwin.close(file) }
            let before = try BookFiles.info(of: file, path)
            guard BookFiles.isRegular(before) else { throw BookFiles.failure("Reading", path, EFTYPE) }
            var hash = SHA256(), at: off_t = 0
            while true {
                var part = Data(count: 1 << 20)
                let count = try BookFiles.fill(&part, from: file, at: at, path)
                hash.update(data: part.prefix(count))
                at += off_t(count)
                if count < part.count { break }
            }
            if at == before.st_size, FileStamp(try BookFiles.info(of: file, path)) == FileStamp(before) {
                return hash.finalize().map { String(format: "%02x", $0) }.joined()
            }
        }
        throw BookFiles.failure("Reading", path, EAGAIN)
    }
}
