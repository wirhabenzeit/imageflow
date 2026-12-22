import Foundation

/// Why a book cannot be opened, changed or saved. The descriptions are meant for the user.
public enum BookError: Error, Equatable {
    /// The folder is no book: it is not a folder, or lacks `project.json` or `photos.json`.
    case notABook(String)
    /// Written by a newer ImageFlow, in a book format this one does not know. Nothing was changed.
    case newerFormat(Int)
    /// A file of the book cannot be read, or does not hold what it should.
    case unreadable(file: String, reason: String)
    /// A save was left unfinished that cannot be finished safely, or the book is opened read-only.
    case interruptedSave(String)
    /// Electron left a sync half done: some files are of one version and some of another. This store does not finish it.
    case unfinishedSync
    /// Another session on this Mac edits the book.
    case alreadyOpen
    /// The session was opened for reading.
    case readOnly
    /// The folder, a manifest or `texts/` cannot be written: a disk or folder without permission, or locked in Finder. The
    /// app opens the book read-only instead.
    case notWritable(String)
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
    /// The session was told that the book had moved, but its folder is still here.
    case stillThere(URL)
    /// The session was told that the book had moved, but its disk is only not connected, or cannot tell where the folder
    /// went. The app asks the user, and then calls `moved(to:confirmed:)`.
    case mayReturn(URL)
    /// There is no question to answer, or not any more.
    case nothingToAnswer
    /// The document rules did not answer in time, or the call was given up because the book closes.
    case rulesSilent
    /// The save failed half-way and could not be taken back. The next save looks at what is on disk and goes on from there.
    case saveInterrupted(String)
    /// There is no room for a save. The book on disk is the one before.
    case diskFull
    /// A save failed for another reason, and was taken back: the book on disk is the one before.
    case saveFailed(String)
    /// The save has not ended in the time the caller gave it. It goes on, and may still succeed.
    case stillSaving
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
            return "A sync of this book was interrupted and is only half done. It has to be finished before the book can be opened."
        case .alreadyOpen: return "This book is already open for editing in another ImageFlow session."
        case .readOnly: return "This book is open for reading only."
        case .notWritable(let name): return "\(name) cannot be changed. You may not have permission, or it is locked."
        case .staleRevision: return "The book changed. Try again using the current book."
        case .invalidChange(let reason): return "The edit was not applied. " + reason
        case .changedOutside(let paths): return "The book changed on disk (\(paths.joined(separator: ", "))). Nothing was saved."
        case .unresolvedConflict(let paths):
            return "\(paths.joined(separator: ", ")) changed outside ImageFlow while it had unsaved edits. Choose which version to keep."
        case .missing: return "The book is no longer where it was. It may have been deleted, or its disk disconnected."
        case .saveInterrupted(let reason): return "The save was interrupted. Your changes are still here; save again to finish it. " + reason
        case .stillThere(let url): return "The book is still at \(url.path)."
        case .mayReturn(let url): return "The book was at \(url.path), and may still be there when its disk is connected."
        case .nothingToAnswer: return "This was already decided."
        case .rulesSilent: return "ImageFlow could not work out this change in time. The book was not changed."
        case .diskFull: return "There is not enough space on the disk to save the book. Your changes are still here."
        case .saveFailed(let reason): return "The book could not be saved. Your changes are still here. " + reason
        case .stillSaving: return "The book is still being saved. Its disk may be slow or not answering."
        case .busy: return "Another program is using this book. Try again in a moment."
        case .closed: return "The book is closed."
        }
    }
}

extension BookError {
    /// Why a save failed, whatever the system said.
    static func saving(_ error: Error, _ name: String) -> BookError {
        if let error = error as? BookError { return error }
        let error = error as NSError
        switch (error.domain, Int32(truncatingIfNeeded: error.code)) {
        case (NSPOSIXErrorDomain, ENOSPC), (NSPOSIXErrorDomain, EDQUOT): return .diskFull
        case (NSPOSIXErrorDomain, EACCES), (NSPOSIXErrorDomain, EPERM), (NSPOSIXErrorDomain, EROFS): return .notWritable(name)
        case (NSCocoaErrorDomain, Int32(NSFileWriteOutOfSpaceError)): return .diskFull
        case (NSCocoaErrorDomain, Int32(NSFileWriteNoPermissionError)), (NSCocoaErrorDomain, Int32(NSFileWriteVolumeReadOnlyError)): return .notWritable(name)
        default: return .saveFailed(error.localizedDescription)
        }
    }

    /// The case without its details, in which names of temporary files differ from one attempt to the next.
    var kind: Substring { String(describing: self).prefix { $0 != "(" } }
}
