import Foundation

/// Why a book cannot be opened, changed or saved. The descriptions are meant for the user.
public enum BookError: Error, Equatable {
    /// The folder is no book: it is not a folder, or lacks `project.json` or `photos.json`.
    case notABook(String)
    /// Written by a newer ImageFlow, in a book format this one does not know. Nothing was changed.
    case newerFormat(Int)
    /// A file of the book cannot be read, or does not hold what it should.
    case unreadable(file: String, reason: String)
    /// Electron left a save unfinished that cannot be finished safely, or the book is open read-only.
    case interruptedSave(String)
    /// Electron left a sync half done, which only it can finish.
    case unfinishedSync
    /// Another session on this Mac edits the book.
    case alreadyOpen
    case readOnly
    /// The edit was computed against a revision that is no longer the current one.
    case staleRevision
    /// The rules returned something the store does not write.
    case invalidChange(String)
    /// The files on disk are not the ones the session last read or wrote.
    case changedOutside([String])
    /// Files changed outside the app while they had unsaved edits: `resolve` decides first.
    case unresolvedConflict([String])
    /// The book folder is gone, or its volume is.
    case missing
    /// The save failed half-way and could not be taken back. Its record is kept: the next save or open finishes it.
    case saveInterrupted(String)
    /// Another program held the book's files for too long.
    case busy
    case closed
}

extension BookError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notABook(let reason): return "This is not an ImageFlow book. " + reason
        case .newerFormat(let version):
            // The words of `newerBookMessage` in src/project.ts.
            return "This book was saved by a newer version of ImageFlow (book format \(version); this version reads formats up to "
                + "\(BookFormat.newest)). Update ImageFlow to open it. The book was not changed."
        case .unreadable(let file, let reason): return "\(file) could not be read. \(reason)"
        case .interruptedSave(let reason): return reason
        case .unfinishedSync:
            return "A sync of this book was interrupted and is only half done. Open the book in ImageFlow 1.0 once to finish it."
        case .alreadyOpen: return "This book is already open for editing in another ImageFlow session."
        case .readOnly: return "This book is open for reading only."
        case .staleRevision: return "The book changed. Try again using the current book."
        case .invalidChange(let reason): return "The edit was not applied. " + reason
        case .changedOutside(let paths): return "The book changed on disk (\(paths.joined(separator: ", "))). Nothing was saved."
        case .unresolvedConflict(let paths):
            return "\(paths.joined(separator: ", ")) changed outside ImageFlow while it had unsaved edits. Choose which version to keep."
        case .missing: return "The book is no longer where it was. It may have been deleted, or its disk disconnected."
        case .saveInterrupted(let reason): return "The save was interrupted and will be finished with the next save or when the book opens again. " + reason
        case .busy: return "Another program is using this book. Try again in a moment."
        case .closed: return "The book is closed."
        }
    }
}
