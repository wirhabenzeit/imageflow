import Foundation
import ImageFlowSync
import ImageFlowSyncSchedule

/// How the sync of a book is shown in its window (src/SyncStatus.tsx): the words, what they stand for, and what a click does.
public struct SyncWords: Equatable, Sendable {
    public enum Tone: Sendable {
        case quiet
        /// The user has to do something, or to know it.
        case attention
    }
    public enum Click: Sendable {
        case none, sync, settings, question
        /// Whether the book is to be converted, as it is on another Mac.
        case conversion
        /// The window for conflicts.
        case conflicts
        /// Whether a book that was deleted from sync is to sync again, or one that synced elsewhere here.
        case deleted, elsewhere
        /// What to do about a template that is gone.
        case template
    }
    public struct Transfer: Equatable, Sendable {
        public let text: String, done: Int, total: Int
        /// What this Mac has goes up whatever the user says; what they fetch does not.
        public var canCancel = false
    }

    public internal(set) var label: String
    /// For the tooltip.
    public internal(set) var detail: String
    public internal(set) var tone = Tone.quiet
    public internal(set) var click = Click.sync
    public internal(set) var isBusy = false
    /// Beside the label.
    public internal(set) var transfer: Transfer?

    /// nil for a book of which nothing is shown: one that does not sync. `syncs`: whether the book is one that does on this Mac, which is not known of one without storage.
    /// `place`: what the user calls the storage; nil when sync is off.
    public init?(_ status: BookSyncStatus, syncs: Bool, place: String?, time: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }) {
        guard let place, let (label, explanation, tone, click) = Self.words(of: status, syncs) else { return nil }
        (self.label, self.tone, self.click) = (label, tone, click)
        var lines = [explanation]
        if let retry = status.retriesAt { lines.append("ImageFlow tries again at \(time(retry)).") }
        if status.originalsLeft > 0 {
            let left = "\(status.originalsLeft) " + (status.originalsLeft == 1 ? "original" : "originals")
            if let why = status.leftBecause { lines.append("\(left) not uploaded: \(why)") } else { lines.append(left + (status.originalsLeft == 1 ? " is" : " are") + " still uploading from this Mac.") }
            if status.originalsHaveNoRoom { self.tone = .attention }
        } else if status.previewsLeft > 0 {
            lines.append("\(status.previewsLeft) " + (status.previewsLeft == 1 ? "preview" : "previews") + " could not be downloaded" + (status.leftBecause.map { ": " + $0 } ?? "."))
        }
        if !status.conflictCopies.isEmpty { lines.append("A version of this Mac was kept beside the book: " + status.conflictCopies.map(\.lastPathComponent).joined(separator: ", ") + ".") }
        if let last = status.lastSynced { lines.append("Last synced at \(time(last)).") }
        switch click {
        case .none: break
        case .sync: lines.append("Click to sync with \(place).")
        case .settings: lines.append("Click to open Settings.")
        case .question, .conversion: lines.append("Click to answer.")
        case .conflicts: lines.append("Click to choose what to keep.")
        case .deleted: lines.append("Click to sync it again, or to keep it on this Mac only.")
        case .elsewhere: lines.append("Click to sync it with \(place).")
        case .template: lines.append("Click for what to do.")
        }
        detail = lines.filter { !$0.isEmpty }.joined(separator: "\n")
        if let moving = status.fetching.map({ ("Downloading originals", $0) }) ?? status.sending.map({ ("Uploading originals", $0) }), moving.1.total > 0 {
            transfer = Transfer(text: moving.0, done: moving.1.done, total: moving.1.total, canCancel: status.fetching != nil)
        }
        if status.isSyncing { (self.label, detail, self.tone, self.click, isBusy) = ("Syncing…", "Syncing with \(place).", .quiet, .none, true) }
    }

    private static func words(of status: BookSyncStatus, _ syncs: Bool) -> (String, String, Tone, Click)? {
        switch status.state {
        case .unavailable(let reason): return syncs ? ("Sync unavailable", reason, .attention, .settings) : nil
        case .off(.neverStarted), .off(.stopped): return nil
        case .off(.otherRemote): return ("Synced elsewhere", "This book last synced somewhere else, so it does not sync here. What it synced before stays where it is.", .attention, .elsewhere)
        case .off(.otherAccount): return ("Another account", "This book synced with another account, so it does not sync with this one.", .attention, .elsewhere)
        case .notYetKnown: return ("Not synced yet", "The book has not synced since it was opened.", .quiet, .sync)
        case .inSync:
            return status.hasEdits ? ("Changes to sync", "This Mac has changes the remote does not have yet.", .quiet, .sync) : ("In sync", "This book matches its synced version.", .quiet, .sync)
        case .waitingForNetwork: return ("Waiting for network", "This Mac is offline. The book syncs once it is not.", .quiet, .sync)
        case .signInNeeded: return ("Sign-in needed", "Sign in to iCloud in System Settings to sync.", .attention, .settings)
        case .storageFull: return ("Sync storage full", "There is no room for this book’s changes. They are saved on this Mac.", .attention, .sync)
        case .needsUpdate: return ("Update to sync", "A newer version of ImageFlow synced this book. Update ImageFlow to sync it here.", .attention, .sync)
        case .question: return ("Which book is this?", "ImageFlow has to know whether this folder is the book it knows, or a copy, before it syncs.", .attention, .question)
        case .convertedElsewhere:
            return ("Converted on another Mac", "Another Mac saved this book in a new format, and this Mac has changes of its own. They sync once this book is converted, too. Until then the book on this Mac stays as it is.",
                    .attention, .conversion)
        case .diverged:
            return ("Changed on two Macs", "The book has conflicting edits on two Macs, so it does not sync by itself. Your edits are saved on this Mac.", .attention, .conflicts)
        case .deleted: return ("Removed from sync", "This book was deleted from sync on another Mac. The book on this Mac stays as it is.", .attention, .deleted)
        case .waitingForUser:
            return ("Changes waiting", "Changes from another Mac wait until you have finished what is open in this window. What you edit here is saved on this Mac, and sent after that.", .quiet, .sync)
        case .remoteBehind: return ("Remote catching up", "The remote does not have everything another Mac synced yet. ImageFlow syncs again once it has caught up.", .quiet, .sync)
        case .stuck(let cause, _): return ("Sync stopped", "The last sync could not be finished, so the book may be partly updated. " + cause.localizedDescription, .attention, .sync)
        case .templateMissing: return ("Sync stopped", SyncEngineError.templateMissing.localizedDescription, .attention, .template)
        case .failed(let text): return ("Sync unavailable", text, .attention, .sync)
        }
    }

    /// Whether a book with this status syncs on this Mac; nil when it does not say.
    public static func syncs(_ state: BookSyncState) -> Bool? {
        switch state {
        case .off, .deleted: return false
        case .unavailable, .notYetKnown, .question, .waitingForNetwork, .signInNeeded, .failed: return nil
        case .inSync, .waitingForUser, .storageFull, .needsUpdate, .convertedElsewhere, .diverged, .remoteBehind, .stuck, .templateMissing: return true
        }
    }
}

/// What File → Sync offers for a book.
public struct SyncOffers: Equatable, Sendable {
    public var syncNow = false, downloadOriginals = false, start = false, stop = false
    /// `status`: nil for a book that is not open for editing.
    public init(_ status: BookSyncStatus?) {
        guard let status else { return }
        switch status.state {
        case .unavailable, .question: return
        case .off(.neverStarted), .off(.stopped): start = !status.isSyncing
        // The user is asked first, as it begins a new history.
        case .off(.otherRemote), .off(.otherAccount), .deleted: start = !status.isSyncing
        default:
            (syncNow, stop) = (!status.isSyncing, true)
            downloadOriginals = !status.isSyncing && status.fetching == nil
        }
    }
}
