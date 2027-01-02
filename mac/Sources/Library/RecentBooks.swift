import Foundation
import ImageFlowConcurrency
import ImageFlowLocations

/// A book that was opened on this Mac.
public struct RecentBook: Identifiable, Equatable, Sendable {
    public let id: String
    public internal(set) var folder: URL, title: String, openedAt: Date, bookID: String?
    /// Finds the folder when it was renamed or moved while the app did not run.
    var bookmark: Data?

    public init(id: String, folder: URL, title: String, openedAt: Date, bookID: String?) { (self.id, self.folder, self.title, self.openedAt, self.bookID) = (id, folder, title, openedAt, bookID) }
    init(id: String, folder: URL, title: String, openedAt: Date, bookID: String?, bookmark: Data?) {
        (self.id, self.folder, self.title, self.openedAt, self.bookID, self.bookmark) = (id, folder, title, openedAt, bookID, bookmark)
    }
}

/// The books that were opened last, for Open Recent and the Welcome window: `recents.json` beside the app's settings, with their covers in `Recent Covers`.
///
/// It is the list (docs/decisions/0021). The one of the system, for the Dock's menu, has neither covers nor a book on a disk that is away, and is made from this one (`SystemRecents`).
/// Nothing of this is ever in a book.
@MainActor
public final class RecentBooks {
    /// The one that was opened last is the first.
    public private(set) var books: [RecentBook] = []
    private var listeners: [() -> Void] = []
    public func onChange(_ body: @escaping () -> Void) { listeners.append(body) }
    private func changed() { for body in listeners { body() } }

    public static let most = 20
    private let file: URL, covers: URL

    public init(folder: URL) {
        (file, covers) = (folder.appendingPathComponent("recents.json"), folder.appendingPathComponent("Recent Covers", isDirectory: true))
        // The name of builds before 1.2.0-beta.1.
        let old = folder.appendingPathComponent("native-recents.json")
        if !FileManager.default.fileExists(atPath: file.path), FileManager.default.fileExists(atPath: old.path) { try? FileManager.default.moveItem(at: old, to: file) }
        read()
    }

    // MARK: The file

    private struct Entry: Codable { var id: String, path: String, title: String, openedAt: Double, bookId: String?, bookmark: Data? }
    private func read() {
        guard hasFile else { return }
        guard let data = try? Data(contentsOf: file) else { return isUnreadable = true }
        // One entry that this version cannot read is no reason to lose the others.
        struct Lenient: Decodable {
            let entry: Entry?
            init(from decoder: Decoder) throws { entry = try? Entry(from: decoder) }
        }
        guard let found = try? JSONDecoder().decode([Lenient].self, from: data) else { return isDamaged = true }
        books = found.compactMap(\.entry).map {
            RecentBook(id: $0.id, folder: URL(fileURLWithPath: $0.path, isDirectory: true), title: $0.title, openedAt: Date(timeIntervalSince1970: $0.openedAt), bookID: $0.bookId, bookmark: $0.bookmark)
        }
    }
    /// What is in the file is no list: it is kept beside the next one. And one that cannot be read is not written over.
    private var isDamaged = false, isUnreadable = false
    /// A list that cannot be written is still that of this run.
    private func write() {
        defer { changed() }
        guard !isUnreadable else { return }
        if isDamaged {
            let aside = file.deletingLastPathComponent().appendingPathComponent("recents.damaged.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: file, to: aside)
            isDamaged = false
        }
        let entries = books.map { Entry(id: $0.id, path: $0.folder.path, title: $0.title, openedAt: $0.openedAt.timeIntervalSince1970, bookId: $0.bookID, bookmark: $0.bookmark) }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: file, options: .atomic)
    }
    /// A list from elsewhere, the one opened last first, each with the JPEG of its cover if it has one: what `ImageFlowLegacyImport` found of the app before this one. Only
    /// while this app has no list of its own, so that it happens once. Returns whether it was taken.
    @discardableResult
    public func begin(with found: [(book: RecentBook, cover: Data?)]) -> Bool {
        guard !hasFile, books.isEmpty else { return false }
        for one in found.prefix(Self.most) {
            books.append(one.book)
            if let cover = one.cover { keep(cover, one.book.id) }
        }
        if !books.isEmpty { write() }
        return !books.isEmpty
    }
    /// Whether this app has written its list, also an empty one.
    public var hasFile: Bool { FileManager.default.fileExists(atPath: file.path) }

    // MARK: What changes it

    /// Those of one place are noted one after the other.
    private let notes = Turns()
    /// The book was opened, or has this place, name or ID now. `isOpening`: it becomes the first. Returns once the disk has been asked, which may take a while where it is asleep.
    public func note(_ folder: URL, title: String, bookID: String?, isOpening: Bool = true, at time: Date = Date()) async {
        await notes.enter(folder.path)
        defer { notes.end(folder.path) }
        // As the file has it, which counts from another year and so keeps a little less of it.
        let bookID = bookID?.lowercased(), time = Date(timeIntervalSince1970: time.timeIntervalSince1970)
        // The same place is the same book for the list, whatever is there now. One that has moved is known by its ID, unless the book that had it is still where it was: a copy the Finder made.
        let listed = index(of: folder).map { books[$0] }, sameID = listed == nil && bookID != nil ? books.filter { $0.bookID == bookID } : []
        let isMarked = listed?.bookmark != nil && listed?.folder == folder
        let (moved, bookmark) = await offMain {
            (Set(sameID.filter { !FileManager.default.fileExists(atPath: $0.folder.path) }.map(\.id)), isMarked ? nil : FileBookmark(folder, readOnly: false).data)
        }
        let at = index(of: folder) ?? books.firstIndex { moved.contains($0.id) }
        guard at != nil || isOpening else { return }
        var book = at.map { books[$0] } ?? RecentBook(id: UUID().uuidString.lowercased(), folder: folder, title: title, openedAt: time, bookID: bookID)
        if !isMarked { book.bookmark = bookmark }
        (book.folder, book.title, book.bookID) = (folder, title, bookID ?? book.bookID)
        if isOpening {
            book.openedAt = time
            if let at { books.remove(at: at) }
            books.insert(book, at: 0)
            for old in books.dropFirst(Self.most) { try? FileManager.default.removeItem(at: cover(old.id)) }
            books = Array(books.prefix(Self.most))
        } else if let at {
            guard books[at] != book else { return }
            books[at] = book
        }
        write()
    }
    private func index(of folder: URL) -> Int? { books.firstIndex { $0.folder.standardizedFileURL.path == folder.standardizedFileURL.path } }

    /// Locate…: the user showed where the book is.
    public func move(_ id: String, to folder: URL) async {
        let bookmark = await offMain { FileBookmark(folder, readOnly: false).data }
        guard let at = books.firstIndex(where: { $0.id == id }) else { return }
        // It may be in the list with that place already.
        if let other = index(of: folder), other != at { return remove(id) }
        books[at].folder = folder
        books[at].bookmark = bookmark
        write()
    }
    public func remove(_ id: String) {
        books.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: cover(id))
        write()
    }
    public func clear() {
        books = []
        try? FileManager.default.removeItem(at: covers)
        write()
    }

    // MARK: Covers

    public func cover(_ id: String) -> URL { covers.appendingPathComponent(id + ".jpg") }
    public func hasCover(_ folder: URL) -> Bool { index(of: folder).map { FileManager.default.fileExists(atPath: cover(books[$0].id).path) } ?? false }
    public func keep(cover: Data, of folder: URL) {
        guard let at = index(of: folder), (try? Data(contentsOf: self.cover(books[at].id))) != cover else { return }
        keep(cover, books[at].id)
        changed()
    }
    private func keep(_ cover: Data, _ id: String) {
        try? FileManager.default.createDirectory(at: covers, withIntermediateDirectories: true)
        try? cover.write(to: self.cover(id), options: .atomic)
    }

    // MARK: Where they are

    /// Where each of them is; one that is nowhere is left out. Not on the main thread: a folder can be on a disk that does not answer.
    public nonisolated static func places(of books: [RecentBook]) async -> [String: URL] {
        await offMain {
            var places: [String: URL] = [:]
            for book in books { places[book.id] = place(of: book) }
            return places
        }
    }
    private nonisolated static func place(of book: RecentBook) -> URL? {
        func isBook(_ folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent("project.json").path) }
        if isBook(book.folder) { return book.folder }
        // Thrown away, it is no book to open.
        return FileBookmark(data: book.bookmark, path: book.folder.path).resolve().flatMap { isBook($0.url) ? $0.url : nil }
    }
}
