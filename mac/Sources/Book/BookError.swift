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
    /// A sync was left half done: some files are of one version and some of another. It was begun on another Mac or in another folder, or cannot
    /// be finished now, or the book is opened read-only. The book is not shown.
    case unfinishedSync
    /// Such a book, of which this Mac has all it takes to finish it, but for one thing: it was begun in the folder at the URL, and it cannot be told whether that
    /// is gone, as its disk is not connected or cannot say (exFAT, FAT). The app asks the user whether they moved the book here, and then opens it with
    /// `finishingSyncHere`.
    case unfinishedSyncElsewhere(URL)
    /// A synced version is only partly in place, and this is why it could not be finished yet. The open session tries again by itself, a closed book with the next opening.
    indirect case syncStuck(BookError)
    /// A synced version is being put in place, which takes a moment. Nothing can be begun in the book until then.
    case syncing
    /// Another session on this Mac edits the book.
    case alreadyOpen
    /// The session was opened for reading.
    case readOnly
    /// The folder, a manifest or `texts/` cannot be written: a disk or folder without permission, or locked in Finder. The
    /// app opens the book read-only instead.
    case notWritable(String)
    /// The book is in a format of ImageFlow 1.1, and the user has not said yet whether it may be saved in the newest one: `BookSession.convert` has their answer.
    case conversionUndecided
    /// The same, and the user has said that it may not.
    case conversionDeclined
    /// Sync carries the formats 1 to 7 only, and this book has a newer one.
    case formatNotSynced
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
    /// Edits made before the book was to be closed are still being carried out.
    case stillEditing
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
            return "A sync of this book was interrupted: some of its files are of the new version and some of the old one. It has to be finished before the book can be used."
        case .unfinishedSyncElsewhere(let url):
            return "A sync of this book was interrupted while the book was at \(url.path). This Mac can finish it, but cannot tell whether the book was moved here or this is a copy."
        case .syncStuck(let cause):
            var reason = cause.errorDescription ?? ""
            // Their own words are about edits that are not saved.
            if case .saveFailed(let why) = cause { reason = why }
            if case .diskFull = cause { reason = "There is not enough space on the disk." }
            return "A synced version of this book is only partly in place. " + reason
        case .syncing: return "ImageFlow is putting a synced version of the book in place."
        case .alreadyOpen: return "This book is already open for editing in another ImageFlow session."
        case .readOnly: return "This book is open for reading only."
        case .notWritable(let name): return "\(name) cannot be changed. You may not have permission, or it is locked."
        case .conversionUndecided: return "This book has to be saved in a new format before it can be edited. It was not changed."
        case .conversionDeclined: return "This book is kept in the format of ImageFlow 1.1, as you chose, and cannot be edited in this version."
        case .formatNotSynced: return "This book is saved in the new format, which is not synced yet. Its changes stay on this Mac."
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
        case .stillEditing: return "ImageFlow is still working on your last changes."
        case .busy: return "Another program is using this book. Try again in a moment."
        case .closed: return "The book is closed."
        }
    }
}

extension BookError {
    static let howToUpdate = "Choose ImageFlow → Check for Updates… to get the newest version."

    /// What the user can do about it, for the alert. nil where the description says all there is, or the user has done nothing that could be
    /// done otherwise. The buttons are the app's.
    public var recoverySuggestion: String? {
        switch self {
        case .notABook: return "Choose a folder that ImageFlow made. It contains project.json and photos.json."
        case .newerFormat: return Self.howToUpdate
        case .unreadable: return "Bring the file back from a backup or an older version, or repair it, then try again."
        case .interruptedSave: return "Open the book for editing on the Mac that saved it last. If that does not help, keep the files it names and contact support."
        case .unfinishedSync: return "Open the book for editing on the Mac that began the sync, which finishes it. If this is a copy of the book, open the original, then make the copy again."
        case .unfinishedSyncElsewhere: return "If you moved the book here, finish the sync here. If the book is still on the other disk, connect that and open the book there."
        case .syncStuck(let cause):
            let hint: String?
            switch cause {
            case .notWritable: hint = "Check Sharing & Permissions and Locked in the Finder’s Get Info window."
            case .diskFull: hint = "Make room on the disk."
            case .saveFailed, .saveInterrupted: hint = nil
            default: hint = cause.recoverySuggestion
            }
            return (hint.map { $0 + " " } ?? "") + "ImageFlow finishes the sync by itself as soon as it can, at the latest when the book is opened again."
        case .syncing: return "Try again in a moment."
        case .alreadyOpen: return "Go to the window that shows it, or quit the other ImageFlow and try again."
        case .readOnly: return "To change it, make a copy, or allow writing to the folder in the Finder and open it again."
        case .notWritable: return "Check Sharing & Permissions and Locked in the Finder’s Get Info window. You can also save a copy elsewhere."
        case .conversionUndecided, .conversionDeclined: return "Choose File → Convert Book… to edit it."
        case .unresolvedConflict: return "Your version is still here, and the other one is on the disk. Nothing is saved until you have chosen."
        case .missing: return "Connect the disk again, or bring the folder back from the Trash. You can also save the texts and the layout as a book elsewhere."
        case .stillThere: return "Open the other folder as a book of its own, or move this one to the Trash first."
        case .mayReturn: return "If you moved the book, go on with the new place. If this is a copy, open it as a book of its own."
        case .diskFull: return "Make room on the disk. ImageFlow tries again by itself. You can also save a copy on another disk."
        case .saveFailed, .saveInterrupted: return "ImageFlow tries again by itself. If it goes on, save a copy on another disk."
        case .stillEditing, .stillSaving: return "Wait a little and try again. If you close without saving, your last changes may be lost."
        case .busy: return "Close the book in the other program, or wait until it is done."
        case .rulesSilent: return "Try again. If it goes on, save the book and open it again."
        case .changedOutside: return "Look at the book as it is now, and try again."
        case .staleRevision, .invalidChange, .nothingToAnswer, .formatNotSynced, .closed: return nil
        }
    }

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

    /// Why a pull could not end, for a book that is between two versions.
    package static func stuck(_ error: Error, _ name: String) -> BookError {
        switch saving(error, name) {
        // They say all there is.
        case let error where [.unfinishedSync, .missing, .closed, .alreadyOpen].contains(error): return error
        case .syncStuck(let cause): return .syncStuck(cause)
        case let cause: return .syncStuck(cause)
        }
    }

    /// The case without its details, in which names of temporary files differ from one attempt to the next.
    var kind: Substring { String(describing: self).prefix { $0 != "(" } }
}
