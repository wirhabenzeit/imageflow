import Foundation
import Synchronization

/// Reads and writes the Markdown files that the text editor edits outside the book (desktop/markdown-file.ts).
///
/// A linked original is written **in place**, and not replaced as the book's own files are: it keeps its inode, permissions, extended attributes (Finder tags), creation date and hard links. That
/// cannot be done in one step, so what is to be written is recorded in the book's state first, with what was there. If the app ends in the middle, `recover` finishes it when the book is opened again,
/// but only a file that is still exactly in between the two.
public enum LinkedText {
    public static let maximum = 5 << 20

    public enum Problem: LocalizedError, Equatable {
        case tooLarge, notUTF8, changed, readOnly(String)
        /// It could not be written, nor put back as it was.
        case torn(String)
        public var errorDescription: String? {
            switch self {
            case .tooLarge: return "Markdown files must be smaller than 5 MB."
            case .notUTF8: return "This Markdown file must use UTF-8 encoding to edit it here."
            case .changed: return "This text changed outside the editor. Review the outside text before saving."
            case .readOnly(let name): return "“\(name)” cannot be written: it is locked, or you have no permission to change it."
            case .torn(let name): return "Saving “\(name)” failed, and the original could not be restored. Your text is kept in this editor. Check the file before you try again."
            }
        }
    }

    /// The text of `bytes`, if writing it again gives the same bytes.
    public static func text(_ bytes: Data) throws -> String {
        guard bytes.count <= maximum else { throw Problem.tooLarge }
        // The initializers of Foundation leave out a byte order mark.
        let text = String(decoding: bytes, as: UTF8.self)
        guard text.utf8.elementsEqual(bytes) else { throw Problem.notUTF8 }
        return text
    }
    /// Not through a link, and only if nobody wrote to it meanwhile. Blocks.
    public static func read(_ path: String) throws -> String {
        do { return try text(BookFiles.read(path, maximum: maximum)) } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EFBIG) { throw Problem.tooLarge }
    }

    /// Books, and texts of one, can have the same original.
    private static let turn = Mutex(())
    private static let recordName = "linked-text-", suffix = ".json"
    private struct Record: Codable { var version = 1; let path: String, before: Data, after: Data }

    /// For tests: called at each point at which the app can end.
    enum Moment: CaseIterable, Sendable { case recorded, half, written, flushed }
    @TaskLocal static var probe: (@Sendable (Moment) throws -> Void)?
    /// A test ends the app here: nothing after it runs, no cleaning up either.
    struct Ended: Error {}

    /// Writes `text` over a file that holds `expected`. Throws `changed`, and writes nothing, if it holds something else. After any other error the file is as it was, unless that error is `torn`. Blocks.
    static func write(_ text: String, to path: String, expecting expected: String, state: StateFolder) throws {
        let (before, after) = (Data(expected.utf8), Data(text.utf8)), name = (path as NSString).lastPathComponent
        guard after.count <= maximum else { throw Problem.tooLarge }
        try turn.withLock { _ in try replace(before, with: after, at: path, name, state) }
    }
    private static func replace(_ before: Data, with after: Data, at path: String, _ name: String, _ state: StateFolder) throws {
        let file: Int32
        do { file = try BookFiles.opened(path, O_RDWR | O_NOFOLLOW | O_NONBLOCK) } catch where BookFiles.isForbidden(error) { throw Problem.readOnly(name) }
        defer { close(file) }
        guard try BookFiles.read(file, path, maximum: maximum) == before else { throw Problem.changed }
        let seen = try BookFiles.info(of: file, path)
        // The name still leads to this file, and nobody wrote to it since.
        func isAsSeen() throws -> Bool {
            let (own, named) = (try BookFiles.info(of: file, path), try BookFiles.info(path))
            return own.st_dev == named.st_dev && FileStamp(own) == FileStamp(named) && FileStamp(own) == FileStamp(seen)
        }
        guard try isAsSeen() else { throw Problem.changed }
        if before == after { return }
        let record = state.path + "/" + recordName + BookFiles.newName() + suffix
        try BookFiles.replace(record, with: JSONEncoder().encode(Record(path: path, before: before, after: after)))
        try BookFiles.syncDirectory(state.path)
        try probe?(.recorded)
        // The record took a while.
        guard (try? isAsSeen()) == true else {
            BookFiles.remove(record)
            throw Problem.changed
        }
        do {
            try put(after, over: file, path)
        } catch let ended as Ended { throw ended } catch {
            do { try put(before, over: file, path, isTold: false) } catch { throw Problem.torn(name) }
            BookFiles.remove(record)
            throw error
        }
        // Another program may have put another file in its place meanwhile. What was typed is then in none that the book has, and the file that was moved away gets its words back.
        let own = try? BookFiles.info(of: file, path), named = try? BookFiles.info(path)
        guard let own, let named, own.st_dev == named.st_dev, own.st_ino == named.st_ino else {
            if (try? BookFiles.read(file, path, maximum: maximum)) == after { do { try put(before, over: file, path, isTold: false) } catch { throw Problem.torn(name) } }
            BookFiles.remove(record)
            throw Problem.changed
        }
        BookFiles.remove(record)
    }
    private static func put(_ bytes: Data, over file: Int32, _ path: String, isTold: Bool = true) throws {
        let half = bytes.count / 2
        try write(bytes.prefix(half), to: file, at: 0, path)
        if isTold { try probe?(.half) }
        try write(bytes.dropFirst(half), to: file, at: half, path)
        guard BookFiles.call(.write, path, { ftruncate(file, off_t(bytes.count)) == 0 }) else { throw BookFiles.failure("Writing", path) }
        if isTold { try probe?(.written) }
        try BookFiles.sync(file, path)
        if isTold { try probe?(.flushed) }
    }
    private static func write(_ bytes: Data, to file: Int32, at start: Int, _ path: String) throws {
        var count = 0
        while count < bytes.count {
            var written = 0
            guard BookFiles.call(.write, path, {
                written = bytes.withUnsafeBytes { pwrite(file, $0.baseAddress! + count, $0.count - count, off_t(start + count)) }
                return written > 0
            }) else { throw BookFiles.failure("Writing", path) }
            count += written
        }
    }

    /// What became of a write that the end of the app cut short.
    public enum Recovery: Equatable, Sendable {
        /// The file has what was typed.
        case finished(String)
        /// Somebody changed the file since. What was typed is in `copy`.
        case changed(String, copy: URL)
        public var words: String {
            switch self {
            case .finished(let name): return "Finished saving “\(name)”, which was interrupted."
            case .changed(let name, let copy): return "Saving “\(name)” was interrupted, and the file has changed since. It was left alone. What you typed is in “\(copy.path)”."
            }
        }
    }
    /// Ends the writes that were cut short, once the book is open. A file that cannot be read now is tried again the next time. Blocks.
    static func recover(_ state: StateFolder) throws -> [Recovery] {
        try turn.withLock { _ in
            try BookFiles.names(in: state.path).filter { $0.hasPrefix(recordName) && $0.hasSuffix(suffix) }.sorted().compactMap { entry in
                let record = state.path + "/" + entry
                guard let bytes = try state.bytes(entry), let own = try? JSONDecoder().decode(Record.self, from: bytes), own.version == 1 else { return nil }
                let name = (own.path as NSString).lastPathComponent
                var answer: Recovery?
                do {
                    let file = try BookFiles.opened(own.path, O_RDWR | O_NOFOLLOW | O_NONBLOCK)
                    defer { close(file) }
                    let now = try BookFiles.read(file, own.path, maximum: 2 * maximum)
                    if now != own.after {
                        if isBetween(now, own.before, own.after) {
                            try put(own.after, over: file, own.path, isTold: false)
                            answer = .finished(name)
                        } else { answer = .changed(name, copy: try keep(own.after, name, state)) }
                    }
                } catch where BookFiles.isMissing(error) { answer = .changed(name, copy: try keep(own.after, name, state)) } catch { return nil }
                BookFiles.remove(record)
                return answer
            }
        }
    }
    /// What was typed is never thrown away.
    private static func keep(_ text: Data, _ name: String, _ state: StateFolder) throws -> URL {
        let folder = state.path + "/recovered-texts"
        try BookFiles.makeFolder(folder, mode: 0o700)
        let copy = folder + "/" + BookFiles.newName().prefix(8) + " " + name
        try BookFiles.writeDurably(text, to: copy)
        return URL(fileURLWithPath: copy)
    }
    /// Whether `now` can be what is left of writing `after` over `before`: every block is of one or the other, as the disk may have taken them in any order.
    static func isBetween(_ now: Data, _ before: Data, _ after: Data) -> Bool {
        guard now.count == before.count || now.count == after.count || now.count > min(before.count, after.count) && now.count < max(before.count, after.count) else { return false }
        // The smallest unit that is written at once. The two halves of `put` meet within one.
        let block = 512, half = after.count / 2
        func holds(_ range: Range<Int>, _ of: Data) -> Bool { range.upperBound <= of.count && now[now.startIndex + range.lowerBound..<now.startIndex + range.upperBound] == of[of.startIndex + range.lowerBound..<of.startIndex + range.upperBound] }
        /// The end of the longer one is there, or the shorter one ended before it.
        var start = 0
        while start < now.count {
            var ends = Set([min(start + block - start % block, now.count)])
            for cut in [half, before.count, after.count] where cut > start && cut < ends.min()! { ends = [cut] }
            let range = start..<ends.min()!
            guard holds(range, before) || holds(range, after) else { return false }
            start = range.upperBound
        }
        return true
    }
}
