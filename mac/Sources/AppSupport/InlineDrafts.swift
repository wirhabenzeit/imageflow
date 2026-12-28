import CryptoKit
import Foundation

/// One backup of the text typed into a field, as the page keeps it (src/inline-draft.ts).
public struct InlineDraft: Codable, Equatable {
    public var session: String
    public var text: String
    public var before: String
    /// Milliseconds since 1970, as the page's `Date.now()`.
    public var at: Double

    /// A text as a notice shows it, quoted and shortened; the whole of it stays in the store or goes to the pasteboard.
    public static func shown(_ text: String, limit: Int = 160) -> String {
        "“" + (text.count > limit ? String(text.prefix(limit)) + "…" : text) + "”"
    }
}

/// The inline-text backups the app keeps for the page: the page's own copy (localStorage) is in a browser cache that is
/// new for each app run, so no later launch finds it again. The app mirrors the page's copy out while a text editor is
/// open, keeps it in a file, and puts it into each new editor page before a field can be opened. The rules are those of src/inline-draft.ts.
public struct InlineDraftStore: Equatable {
    static let perField = 3
    static let fields = 40
    static let maximumAge: Double = 30 * 24 * 60 * 60 * 1000

    public private(set) var drafts: [String: [InlineDraft]] = [:]

    public init() {}

    /// What the page's `localStorage.getItem('imageflow.inline-text-drafts')` held; anything unreadable is nothing.
    init(pageJSON: String?, now: Double = Date().timeIntervalSince1970 * 1000) {
        guard let pageJSON, let data = pageJSON.data(using: .utf8),
              let parsed = try? JSONDecoder().decode([String: [LenientDraft]].self, from: data) else { return }
        for (field, list) in parsed {
            let valid = list.compactMap(\.draft).filter { now - $0.at < Self.maximumAge }
            if !valid.isEmpty { drafts[field] = Array(valid.prefix(Self.perField)) }
        }
        prune()
    }

    public var isEmpty: Bool { drafts.isEmpty }

    /// The store as the page reads it. The keys are sorted so the same drafts always give the same text.
    public var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(drafts) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The page's copy replaces ours: it is the one that knows what it saved and what it forgot. Never called with a
    /// page that has not been given ours yet.
    public mutating func mirror(pageJSON: String?, now: Double = Date().timeIntervalSince1970 * 1000) {
        self = InlineDraftStore(pageJSON: pageJSON, now: now)
    }

    private mutating func prune() {
        drafts = drafts.filter { !$0.value.isEmpty }
        if drafts.count > Self.fields {
            let newest = drafts.sorted { ($0.value.first?.at ?? 0) > ($1.value.first?.at ?? 0) }.prefix(Self.fields)
            drafts = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
    }

    /// A draft the page wrote may have lost a field to an older script; one that cannot be read is dropped, not fatal.
    private struct LenientDraft: Decodable {
        let draft: InlineDraft?
        init(from decoder: Decoder) throws { draft = try? InlineDraft(from: decoder) }
    }

    // MARK: A file

    public static func load(from url: URL) -> InlineDraftStore {
        InlineDraftStore(pageJSON: try? String(contentsOf: url, encoding: .utf8))
    }

    /// Written whole and moved into place, readable by the user alone: a reader never sees half a file.
    public func save(to url: URL) {
        // The last draft gone: the file goes with it.
        if isEmpty { try? FileManager.default.removeItem(at: url); return }
        do {
            let folder = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let temporary = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
            guard FileManager.default.createFile(atPath: temporary.path, contents: Data(json.utf8),
                                                 attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            if rename(temporary.path, url.path) != 0 {
                try? FileManager.default.removeItem(at: temporary)
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            fputs("Could not keep the unsaved text: \(error.localizedDescription)\n", stderr)
        }
    }

    // MARK: Where a book's file is

    /// The folder that holds one file of backups per book, so two running apps never write the same file. A test run
    /// (`IMAGEFLOW_TEST_CONTROL`) keeps it under its own work folder, never in the account's Application Support.
    public static func folder(environment: [String: String], work: URL, support: URL, bundleIdentifier: String?,
                              inPlace: Bool = true) -> URL {
        if let path = environment["IMAGEFLOW_DRAFT_STORE"], !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
        // A temporary copy's backups die with its work folder: they would never be offered again.
        if environment["IMAGEFLOW_TEST_CONTROL"] == "1" || !inPlace {
            return work.appendingPathComponent("inline-drafts", isDirectory: true)
        }
        return support.appendingPathComponent(bundleIdentifier ?? "ImageFlow", isDirectory: true)
            .appendingPathComponent("inline-drafts", isDirectory: true)
    }

    /// Removes the files nothing was saved to for as long as a draft is kept.
    public static func removeExpired(in folder: URL, now: Date = Date()) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.pathExtension == "json" {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, now.timeIntervalSince(modified) * 1000 > maximumAge { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// One book's file, named by the key the editor page files the book's drafts under (it stays with the book when the
    /// folder is renamed or moved, and no other book has it); `bookKey` is the book's place only until the book has said it.
    public static func file(in folder: URL, bookKey: String) -> URL {
        let name = SHA256.hash(data: Data(bookKey.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32)
        return folder.appendingPathComponent(String(name) + ".json")
    }
}
