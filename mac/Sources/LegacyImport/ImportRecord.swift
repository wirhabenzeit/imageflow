import Foundation
import ImageFlowBook

/// What has been imported of the Electron app's data on this Mac, and what has not yet and why: one small file for each thing there is to import, in `legacy-import` beside
/// the books' state. There is no mark that says "all done": each file is written when its own step has ended, so an import that is cut off anywhere goes on with the next thing,
/// and one that is run again finds every step that has ended and leaves it alone.
///
/// The items are `settings`, `recents`, and `book-<key>` for each book folder the Electron app kept state of, by the key it had for the folder.
struct ImportRecord: Sendable {
    let folder: URL

    init(_ locations: BookLocations) { self.init(books: locations.books) }
    init(books: URL) { folder = books.appendingPathComponent("legacy-import", isDirectory: true) }

    /// Why an item is not done. All but the last two wait for the book, and are settled when it is opened.
    enum Waiting: String, Codable, Sendable, CaseIterable {
        /// Its state is here. The book itself has not been looked at since: a release from before ADR 0010 may have left a lock or the journal of a save inside it.
        case bookNotSeen
        /// The Electron app left a save unfinished, which is finished in the book.
        case interruptedSave
        /// The Electron app staged a pull and did not finish it. It is finished forward in the book.
        case stagedPull
        /// Only the book says which book it is: the Electron app's record names no `bookId`, or names another than the book has.
        case idInBook
        /// The key does not say which folder it is of (a volume without a UUID), so the folder is known only when it is there.
        case folderUnknown
        /// This Mac has state under the book's id or of its folder already, or another folder of the Electron app may be the book with that id. Which is which is found
        /// out with the book in hand, as ever.
        case idInUse
        /// The Electron app's record of the book cannot be read. Nothing waits for the book: somebody has to look at the file.
        case unreadable
        /// The step was tried and failed, as on a full disk. The next start tries again.
        case failed

        var needsBook: Bool { self != .unreadable && self != .failed }
    }

    struct Entry: Codable, Equatable, Sendable {
        var version = 1
        /// Whether what the Electron app had was copied. From then on it is never read there again: what is lost here later must not come back as it was then, with an old
        /// sync base, and with approvals the user has taken back since.
        var taken: Bool
        /// nil with `taken`: the item is done.
        var waiting: Waiting?
        /// For whoever reads the file: what was found.
        var detail: String?
        var at: String

        init(taken: Bool, waiting: Waiting? = nil, detail: String? = nil) {
            (self.taken, self.waiting, self.detail) = (taken, waiting, detail)
            at = Date().formatted(.iso8601)
        }
        var isDone: Bool { taken && waiting == nil }
        /// Without the time, which says nothing of what is there.
        func says(_ other: Entry?) -> Bool { taken == other?.taken && waiting == other?.waiting && detail == other?.detail }
    }

    static let settings = "settings", recents = "recents"
    static func book(_ key: String) -> String { "book-" + key }

    /// nil for an item that was never looked at. One that cannot be read counts as that: its step is done again, which every step allows.
    func entry(_ item: String) throws -> Entry? {
        let bytes: Data
        do { bytes = try BookFiles.read(folder.path + "/" + item + ".json", maximum: 1 << 20) } catch where BookFiles.isMissing(error) { return nil }
        guard let entry = try? JSONDecoder().decode(Entry.self, from: bytes), entry.version == 1 else { return nil }
        return entry
    }

    /// The disk has it when this returns. Nothing is written when the item says so already.
    func note(_ item: String, _ entry: Entry) throws {
        guard try !entry.says(self.entry(item)) else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try BookFiles.replace(folder.path + "/" + item + ".json", with: try encoder.encode(entry))
        try BookFiles.syncDirectory(folder.path)
    }

    func all() throws -> [String: Entry] {
        guard let names = try BookFiles.answer({ try BookFiles.names(in: folder.path) }) else { return [:] }
        var found: [String: Entry] = [:]
        for name in names where name.hasSuffix(".json") {
            let item = String(name.dropLast(5))
            found[item] = try entry(item)
        }
        return found
    }
}
