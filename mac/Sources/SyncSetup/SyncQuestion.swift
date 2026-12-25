import Foundation
import ImageFlowBook
import ImageFlowSyncSchedule

/// What the user is asked before something happens to a book's sync, in the words of the Electron app (desktop/main.ts, desktop/sync-library.ts). The last button changes nothing.
public struct SyncQuestion: Equatable, Sendable {
    public let message: String, detail: String, buttons: [String]
    /// The button that cannot be taken back, and that Return does not press.
    public var destructive: Int?
    public init(message: String, detail: String, buttons: [String], destructive: Int? = nil) { (self.message, self.detail, self.buttons, self.destructive) = (message, detail, buttons, destructive) }

    /// Keep Here Only, Sync Again.
    public static func deletedElsewhere(_ name: String) -> SyncQuestion {
        SyncQuestion(message: "This book was deleted from sync on another Mac.", detail: "Keep “\(name)” on this Mac only, or sync it again as a new book? Copies on other Macs stay as they are.",
                     buttons: ["Keep Here Only", "Sync Again", "Cancel"])
    }
    /// Start Syncing Here, Don’t Sync.
    public static func elsewhere(_ name: String, _ place: String, otherAccount: Bool) -> SyncQuestion {
        SyncQuestion(message: otherAccount ? "This book last synced with another account." : "This book last synced somewhere else.",
                     detail: "Start syncing “\(name)” with “\(place)”, as a new history? What it synced before stays where it is. If you don’t, it does not sync on this Mac until you choose File → Sync → Start Syncing.",
                     buttons: ["Start Syncing Here", "Don’t Sync", "Cancel"])
    }
    public static func trust(_ name: String) -> SyncQuestion {
        SyncQuestion(message: "Trust this book and sync it?", detail: "Only books you trust sync. “\(name)” was not trusted on this Mac. Trust it only if you made it or got it from someone you trust: on your other Macs "
                        + "its template may then load maps or data from the sites it declares without asking.", buttons: ["Trust and Sync", "Cancel"])
    }
    public static func stop(_ name: String, _ place: String) -> SyncQuestion {
        SyncQuestion(message: "Stop syncing “\(name)” on this Mac?", detail: "The book and its copy in “\(place)” stay as they are. Other Macs keep syncing.", buttons: ["Stop Syncing", "Cancel"])
    }

    /// What a book that is to be deleted from the storage has on this Mac.
    public enum Here: Equatable, Sendable {
        /// The book is not on this Mac.
        case nothing
        /// It is, without so many of its originals; nil when that cannot be told.
        case book(originalsNotHere: Int?, versionsNotHere: Int)
        public init(_ warning: SyncDeletionWarning) { self = .book(originalsNotHere: warning.originalsNotHere.count, versionsNotHere: warning.versionsNotHere.count) }
    }
    public static func delete(_ name: String, _ place: String, _ here: Here) -> SyncQuestion {
        var detail = "It is removed from “\(place)”, and every Mac stops syncing it."
        switch here {
        case .nothing: detail += " It is not on this Mac: unless another Mac still has a copy, the book is deleted for good."
        case .book(let originals, let versions):
            detail += " The copy on this Mac stays where it is. "
            switch originals {
            case nil: detail += "Originals that are not on this Mac are removed with it, unless another Mac has them."
            case 0: detail += "This Mac has all its originals."
            case 1: detail += "1 original of this book is not on this Mac: it is removed with it, unless another Mac has it."
            case let count?: detail += "\(count) originals of this book are not on this Mac: they are removed with it, unless another Mac has them."
            }
            if versions > 0 { detail += " " + (versions == 1 ? "A version of another Mac is" : "\(versions) versions of other Macs are") + " not in the copy on this Mac." }
        }
        // Get them first, or delete.
        let offersOriginals: Bool
        if case .book(let count?, _) = here, count > 0 { offersOriginals = true } else { offersOriginals = false }
        return SyncQuestion(message: "Delete “\(name)” from sync?", detail: detail, buttons: ["Delete from Sync"] + (offersOriginals ? ["Download Originals First"] : []) + ["Cancel"], destructive: 0)
    }

    /// Sync Again, Show in Finder.
    public static func templateMissing(_ name: String) -> SyncQuestion {
        SyncQuestion(message: "The template of “\(name)” is missing.", detail: "The folder “template” in the book is gone or empty. Put it back, from a backup or another copy of the book, and sync again. "
                        + "Nothing was sent, as the template would else be deleted on your other Macs, too.", buttons: ["Sync Again", "Show in Finder", "Cancel"])
    }

    /// What can be done about a book that does not open, as a sync of it was cut off. nil for an error about something else.
    public static func repair(_ name: String, _ error: any Error) -> (SyncQuestion, [SyncRepairChoice])? {
        let copy = "Open a Copy…", about = "A copy may have some pages, texts or parts of the template of the new version and some of the old one, which may not fit together. It is a book of its own and does not sync by itself. "
            + "The book itself stays as it is, and the whole version is still in the sync, where another Mac or a fresh download gets it."
        func question(_ detail: String, _ first: (String, SyncRepairChoice)) -> (SyncQuestion, [SyncRepairChoice]) {
            (SyncQuestion(message: "“\(name)” cannot be opened: a sync of it was not finished.", detail: detail + "\n\n" + about, buttons: [first.0, copy, "Cancel"]), [first.1, .copy])
        }
        switch error as? BookError {
        case .unfinishedSyncElsewhere(let place):
            return question("It was begun when the book was at \(place.path). If you moved the book here from there, it can be finished here. Do not if this is a copy of a book that is still there.", ("I Moved It Here", .finishHere))
        case .unfinishedSync: return question("Files of the new version are missing, and could not be fetched from the sync storage. Try again when it can be reached.", ("Try Again", .tryAgain))
        case .syncStuck(let cause): return question(cause.localizedDescription + " Try again when that is out of the way.", ("Try Again", .tryAgain))
        default: return nil
        }
    }
    /// Told once the copy is there. `asides`: files that the sync, or a save, had moved aside.
    public static func copied(_ place: URL, asides: [URL]) -> SyncQuestion? {
        guard !asides.isEmpty else { return nil }
        return SyncQuestion(message: "“\(place.lastPathComponent)” has files that the sync had moved aside.", detail: "\(asides.count) hidden " + (asides.count == 1 ? "file" : "files") + " in it, whose names begin with “.imageflow”, are no part of the book. "
                                + "They may be the only ones of the old version on this Mac, so they were kept.", buttons: ["OK"])
    }
}
public enum SyncRepairChoice: Equatable, Sendable { case finishHere, tryAgain, copy }
