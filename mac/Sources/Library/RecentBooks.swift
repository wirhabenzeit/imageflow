import Foundation

/// A book that was opened on this Mac.
public struct RecentBook: Identifiable, Equatable, Sendable {
    public let id: String
    public internal(set) var folder: URL, title: String, openedAt: Date, bookID: String?
    /// Finds the folder when it was renamed or moved while the app did not run.
    var bookmark: Data?
}

/// The books that were opened last, for Open Recent and the Welcome window: `recents.json` beside the app's settings, with their covers in `Recent Covers`. The Electron app keeps a list of
/// its own in `recent-documents.json`; the first start takes over what is in it.
///
/// Nothing of this is ever in a book.
@MainActor
public final class RecentBooks {
    /// The one that was opened last is the first.
    public private(set) var books: [RecentBook] = []
    public var onChange: () -> Void = {}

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
        guard let data = try? Data(contentsOf: file) else { return takeOver() }
        books = ((try? JSONDecoder().decode([Entry].self, from: data)) ?? []).map {
            RecentBook(id: $0.id, folder: URL(fileURLWithPath: $0.path, isDirectory: true), title: $0.title, openedAt: Date(timeIntervalSince1970: $0.openedAt), bookID: $0.bookId, bookmark: $0.bookmark)
        }
    }
    /// A list that cannot be written is still that of this run.
    private func write() {
        let entries = books.map { Entry(id: $0.id, path: $0.folder.path, title: $0.title, openedAt: $0.openedAt.timeIntervalSince1970, bookId: $0.bookID, bookmark: $0.bookmark) }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: file, options: .atomic)
        onChange()
    }
    private func takeOver() {
        struct Old: Decodable { let id: String, path: String, title: String, openedAt: String, cover: String?, bookId: String? }
        struct Lenient: Decodable {
            let value: Old?
            init(from decoder: Decoder) throws { value = try? Old(from: decoder) }
        }
        guard let data = try? Data(contentsOf: file.deletingLastPathComponent().appendingPathComponent("recent-documents.json")), let old = try? JSONDecoder().decode([Lenient].self, from: data) else { return }
        for one in old.compactMap(\.value).prefix(Self.most) where one.path.hasPrefix("/") && UUID(uuidString: one.id) != nil {
            books.append(RecentBook(id: one.id, folder: URL(fileURLWithPath: one.path, isDirectory: true), title: one.title, openedAt: LibraryTime.date(one.openedAt) ?? .distantPast, bookID: one.bookId?.lowercased()))
            // A data URL.
            if let cover = one.cover, let comma = cover.firstIndex(of: ","), let bytes = Data(base64Encoded: String(cover[cover.index(after: comma)...])) { keep(bytes, one.id) }
        }
        if !books.isEmpty { write() }
    }

    // MARK: What changes it

    /// The book was opened, or has this place, name or ID now. `isOpening`: it becomes the first.
    public func note(_ folder: URL, title: String, bookID: String?, isOpening: Bool = true, at time: Date = Date()) {
        // As the file has it, which counts from another year and so keeps a little less of it.
        let bookID = bookID?.lowercased(), time = Date(timeIntervalSince1970: time.timeIntervalSince1970)
        // The same place is the same book for the list, whatever is there now. One that has moved is known by its ID, unless the book that had it is still where it was: a copy the Finder made.
        let at = index(of: folder) ?? books.firstIndex { $0.bookID != nil && $0.bookID == bookID && !FileManager.default.fileExists(atPath: $0.folder.path) }
        guard at != nil || isOpening else { return }
        var book = at.map { books[$0] } ?? RecentBook(id: UUID().uuidString.lowercased(), folder: folder, title: title, openedAt: time, bookID: bookID)
        (book.folder, book.title, book.bookID) = (folder, title, bookID ?? book.bookID)
        if book.bookmark == nil || at.map({ books[$0].folder != folder }) == true { book.bookmark = try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) }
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
    public func move(_ id: String, to folder: URL) {
        guard let at = books.firstIndex(where: { $0.id == id }) else { return }
        // It may be in the list with that place already.
        if let other = index(of: folder), other != at { return remove(id) }
        books[at].folder = folder
        books[at].bookmark = try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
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
        onChange()
    }
    private func keep(_ cover: Data, _ id: String) {
        try? FileManager.default.createDirectory(at: covers, withIntermediateDirectories: true)
        try? cover.write(to: self.cover(id), options: .atomic)
    }

    // MARK: Where they are

    /// Where each of them is; one that is nowhere is left out. Not on the main thread: a folder can be on a disk that does not answer.
    public nonisolated static func places(of books: [RecentBook]) async -> [String: URL] {
        await Task.detached(priority: .userInitiated) {
            var places: [String: URL] = [:]
            for book in books { places[book.id] = place(of: book) }
            return places
        }.value
    }
    private nonisolated static func place(of book: RecentBook) -> URL? {
        func isBook(_ folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent("project.json").path) }
        if isBook(book.folder) { return book.folder }
        var isStale = false
        guard let bookmark = book.bookmark, let folder = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &isStale), isBook(folder),
              // Thrown away, it is no book to open.
              !folder.pathComponents.contains(".Trash") else { return nil }
        return folder
    }
}
