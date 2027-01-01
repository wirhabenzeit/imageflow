import Foundation
import ImageFlowBook
import ImageFlowConcurrency
import ImageFlowLibrary
import ImageFlowSyncSetup

/// Takes over what the Electron app (ImageFlow 1.0 and 1.1) left on this Mac. It is the one door: the app calls `atLaunch` once, and the store asks for the rest when a
/// book is opened (`FormerApp`, through `locations`). Nothing else in the app reads that app's data.
///
/// **By any way in.** There is no version check and no flag of an update: each start looks at what is there. A Mac that was updated, one where this app was downloaded beside
/// the old data, one restored from a backup with a record of an earlier import beside it, or a second start after a first that was killed: all find the record
/// (`ImportRecord`) and go on with what it does not call done.
///
/// **What is imported at the start, without the books:** the settings (sync setup, update channel, appearance, agent access), the list of recent books, and of each book
/// whose sync record names its `bookId` the history of its saves, its approvals, the index of its previews and its sync record. A book on a disk that is away is found later
/// by its folder itself, which the key of the Electron app's state names and `home.json` records.
///
/// **What waits for the book** stays in the record with the reason, and is settled by the store when the book is opened: a save or a pull that Electron left unfinished,
/// which are finished there; a journal inside a book from before ADR 0010; and state of a book whose id only the book says.
///
/// **To be removed from the app with 1.3.0** (ADR 0018), with `ImageFlowLegacyImport` in mac/Info.plist. `leftOver` stays in the app; the importer of late arrivals is built from this module alone.
public struct LegacyImport: Sendable {
    /// ImageFlow's folder in Application Support, where the Electron app has `persistence`, `source-access` and `source-cache`.
    let userData: URL
    /// Where this app's settings are, with the Electron app's `settings.json` and `recent-documents.json` beside them.
    let settings: URL
    /// The store's own state of the books, where the record is, too.
    let books: URL

    public init(userData: URL, settings: URL, books: URL) { (self.userData, self.settings, self.books) = (userData, settings, books) }

    /// Where the store keeps its state of books, and whom it asks what the Electron app left of them.
    public static func locations(books: URL, userData: URL) -> BookLocations { BookLocations(books: books, former: ElectronFolders(userData: userData)) }

    private var locations: BookLocations { Self.locations(books: books, userData: userData) }
    private var record: ImportRecord { ImportRecord(books: books) }

    // MARK: - What it says

    /// One thing there is to import, and how far that is.
    public struct Item: Equatable, Sendable {
        /// `settings`, `recents`, or `book-` and the key of the book's folder in the Electron app.
        public let name: String
        public let isDone: Bool
        /// Why not, in a word: a case of `ImportRecord.Waiting`.
        public let waiting: String?
        public let detail: String?
        /// It waits for its book to be opened, which may be on a disk that is away. If not, and it is not done, it failed or cannot be read, and the next start tries again.
        public let needsBook: Bool
    }

    /// Everything the record has, by name.
    public func items() -> [Item] {
        ((try? record.all()) ?? [:]).sorted { $0.key < $1.key }.map { name, entry in
            Item(name: name, isDone: entry.isDone, waiting: entry.waiting?.rawValue, detail: entry.detail, needsBook: entry.waiting?.needsBook == true)
        }
    }

    /// What the Electron app left here that is neither taken over nor waiting for its book, by the names of `items()`: the step failed, or was never tried, or cannot be noted. It compares
    /// what is there with the record and imports nothing, so it also answers in a version that no longer imports (#810). Empty on a Mac that never had that app.
    ///
    /// `books`: whether the books count, as in `atLaunch`. `retried`: only what the next start tries again. A record of the Electron app that cannot be read is left out then: no start
    /// and no version reads it, so nothing is to be waited for, and whoever holds an update back for it holds it back for good.
    public func leftOver(books: Bool = true, retried: Bool = false) -> [String] {
        let known = (try? record.all()) ?? [:]
        let there = (has("settings.json") ? [ImportRecord.settings] : []) + (has("recent-documents.json") ? [ImportRecord.recents] : []) + (books ? keys().map(ImportRecord.book) : [])
        return there.filter { name in known[name].map { !$0.isDone && $0.waiting?.needsBook != true && !(retried && $0.waiting == .unreadable) } ?? true }
    }

    // MARK: - At launch

    /// The settings and the recent books at once, before the first window needs them; then, in the background, the books. `log` gets a line for each thing that was done
    /// or went wrong, from any thread. Returns what the first part did; `whenDone` gets the whole record once the books are through.
    @MainActor @discardableResult
    public func atLaunch(_ settings: NativeSettings, _ recents: RecentBooks, books: Bool = true, log: @escaping @Sendable (String) -> Void,
                         whenDone: @escaping @Sendable ([Item]) -> Void = { _ in }) -> [Item] {
        importSettings(into: settings, log: log)
        importRecents(into: recents, log: log)
        let first = items()
        guard books else { return first }
        Task(priority: .utility) {
            await offMain(priority: .utility) {
                importBooks(log: log)
                whenDone(items())
            }
        }
        return first
    }

    /// A step that fails is noted with the reason, and tried again at the next start. The record itself may not be writable either: then the step is still idempotent.
    private func step(_ item: String, log: (String) -> Void, _ body: () throws -> String?) {
        do {
            guard try record.entry(item)?.isDone != true else { return }
            let done = try body()
            try record.note(item, .init(taken: true))
            if let done { log(done) }
        } catch {
            log("Importing \(item) from the other app failed: \(error.localizedDescription)")
            try? record.note(item, .init(taken: false, waiting: .failed, detail: error.localizedDescription))
        }
    }

    /// Without the Electron app's file there is nothing to import and nothing to note: if it comes later, as from a backup, it is looked at then.
    private func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: settings.appendingPathComponent(name).path) }

    func importSettings(into settings: NativeSettings, log: (String) -> Void) {
        guard has("settings.json") else { return }
        step(ImportRecord.settings, log: log) {
            // With settings of its own this app has chosen already, perhaps in a build from before the record.
            let taken = try ElectronSettings.takeOver(into: settings)
            return taken.isEmpty ? nil : "Taken over from the settings of the other app: " + taken.joined(separator: ", ")
        }
    }

    @MainActor func importRecents(into recents: RecentBooks, log: (String) -> Void) {
        guard has("recent-documents.json") else { return }
        step(ImportRecord.recents, log: log) {
            recents.begin(with: ElectronRecents.books(settings)) ? "Taken over the recent books of the other app" : nil
        }
    }

    // MARK: - Books

    /// Every book folder the Electron app kept something of, by its key: a folder in `persistence`, or approvals or an index of previews alone.
    func keys() -> [String] {
        let folders = ElectronFolders(userData: userData)
        var found = Set(((try? BookFiles.names(in: folders.state.path)) ?? []).filter { $0.range(of: "^(volume-[0-9a-f-]{36}|[0-9]+)-[0-9]+-[0-9]+$", options: .regularExpression) != nil })
        // Those two folders also hold files under older names, by the number of the device: these are found through the key (`ElectronState.approvals`).
        for place in [folders.approvals, folders.sources] {
            for name in (try? BookFiles.names(in: place.path)) ?? [] where name.hasPrefix("volume-") && name.hasSuffix(".json") { found.insert(String(name.dropLast(5))) }
        }
        return found.sorted()
    }

    /// Looks at each book the record does not call done, and does of it what can be done without the book. May be cut off anywhere and run again: a book's state is made
    /// whole beside its place and renamed into it (`BookClaim.begin`), and the record is written after that, so a step that is repeated finds the state and only notes it.
    ///
    /// `upTo`: for tests, as if it were cut off after so many books.
    func importBooks(upTo limit: Int = .max, log: (String) -> Void) {
        let recents = ElectronRecents.read(settings)
        for key in keys().prefix(limit) {
            let item = ImportRecord.book(key)
            do {
                let known = try record.entry(item), entry = try look(at: key, known, recents)
                try record.note(item, entry)
                if !entry.says(known) { log("Import of \(item): " + (entry.isDone ? "done" : (entry.waiting?.rawValue ?? "") + (entry.detail.map { " (" + $0 + ")" } ?? ""))) }
            } catch {
                log("Importing \(item) from the other app failed: \(error.localizedDescription)")
                // What was taken stays taken.
                let taken = (try? ElectronState(key: key, locations).isTaken) ?? false
                try? record.note(item, .init(taken: taken, waiting: .failed, detail: error.localizedDescription))
            }
        }
    }

    /// What the record says of the book after this: its state is made here if that can be done without the book.
    private func look(at key: String, _ known: ImportRecord.Entry?, _ recents: [ElectronRecents.Entry]) throws -> ImportRecord.Entry {
        let book: ElectronState
        // Something else than a folder under the name of one.
        do { book = try ElectronState(key: key, locations) } catch { return .init(taken: false, waiting: .unreadable, detail: error.localizedDescription) }
        let taken = try book.isTaken
        // What Electron left unfinished is finished in the book, also when its state was taken over before: Electron was used again since.
        let sync: StateFolder.Sync?
        do { sync = try book.sync() } catch let error as BookError { return .init(taken: taken, waiting: .unreadable, detail: error.localizedDescription) }
        if sync?.unfinished == true { return .init(taken: taken, waiting: .stagedPull) }
        if let state = book.state, try BookFiles.infoIfPresent(state.path + "/" + PendingSave.name) != nil { return .init(taken: taken, waiting: .interruptedSave) }
        // Taken by a claim, or by a build from before the record, which had the book in hand.
        if let known, known.taken { return known.waiting == .bookNotSeen ? known : .init(taken: true) }
        if taken { return .init(taken: true, detail: "taken over by an earlier version") }

        guard let identity = book.identity else { return .init(taken: false, waiting: .folderUnknown) }
        // A start that was cut off between the state and the record, or a claim that was: the state is there, and names this key.
        if try BookClaim.states(locations).contains(where: { state in try BookHome.read(state).map { $0.folder == identity && $0.formerKey == key } == true }) {
            return .init(taken: true, waiting: .bookNotSeen)
        }
        guard let sync, let id = sync.id, UUID(uuidString: id) != nil else {
            return .init(taken: false, waiting: .idInBook, detail: sync == nil ? "the book never synced" : "the sync record names no book")
        }
        // Another folder that may be the book with this id: Electron gave a copy the id and a state of its own. The one that syncs is the book, and where two say the
        // same, the one that is opened first (`BookClaim`). A record from before records named the book counts for whatever book is in its folder.
        for other in keys() where other != key {
            guard let theirs = try? ElectronState(key: other, locations), let folder = theirs.identity, try !theirs.isTaken, let record = try? theirs.sync(),
                  record.claim >= sync.claim, record.id == nil || record.id == id else { continue }
            let isRival: Bool
            switch try folder.place(lastSeen: nil) {
            case .at(let place):
                let there = BookFormat.id(of: try BookFiles.answer { try BookDisk.manifest(BookPath.project, in: place) } ?? nil)
                isRival = there == id || there == nil && record.id == id
            case .unknown: isRival = record.id == id
            case .gone: isRival = false
            }
            if isRival { return .init(taken: false, waiting: .idInUse, detail: "another folder may be this book: " + other) }
        }
        // Where the folder is, if it is there: then the book says whether it still has that id.
        let listed = recents.filter { $0.bookId?.lowercased() == id }
        var path = listed.count == 1 ? listed[0].path : nil
        if case .at(let place) = try identity.place(lastSeen: path) {
            path = place
            let found = BookFormat.id(of: try BookFiles.answer { try BookDisk.manifest(BookPath.project, in: place) } ?? nil)
            if let found, found != id { return .init(taken: false, waiting: .idInBook, detail: "the book has another id than its sync record") }
        }
        guard try BookClaim.begin(id, for: identity, lastSeen: path, from: book, locations) else {
            return .init(taken: false, waiting: .idInUse, detail: "this Mac has state of the book or of its folder already")
        }
        return .init(taken: true, waiting: .bookNotSeen)
    }
}
