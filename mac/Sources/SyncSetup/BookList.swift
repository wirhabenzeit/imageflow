import Foundation
import ImageFlowBook
import ImageFlowSync
import ImageFlowSyncSchedule

/// One line of Synced Books: a book of this Mac that syncs or did, or one that only the storage has.
public struct SyncedBookRow: Identifiable, Equatable, Sendable {
    public enum Action: String, Sendable {
        case open = "Open", showInFinder = "Show in Finder", download = "Download…", cancelDownload = "Cancel Download"
        case start = "Start Syncing", stop = "Stop Syncing on This Mac…", syncAgain = "Sync Again", keepHere = "Keep Here Only", resolve = "Resolve Conflicts…", delete = "Delete from Sync…", forget = "Remove from List"
    }
    /// The `bookId` where it is known, else the folder.
    public let id: String
    public let bookID: String?, folder: URL?
    /// The same folder by the one URL it has however it is written (`SyncScheduler.plain`).
    public let resolved: URL?
    public let title: String, place: String, status: String
    public let needsUser: Bool, isBusy: Bool
    /// The switch; nil for a book that is not on this Mac.
    public let isOn: Bool?
    /// The first is the one that the row has a button for, if it is `download`, `cancelDownload` or `resolve`.
    public let actions: [Action]
    /// What the storage has of the book, for its cover and its size.
    public let listing: SyncRemote.Listing?
}

/// A book of this Mac, as the app knows it.
public struct LocalSyncedBook: Sendable {
    public let folder: URL, bookID: String?, title: String
    /// `folder` as `SyncScheduler.plain` has it: found once, as it takes the disk.
    public let resolved: URL
    /// nil for a book whose sync has said nothing since the app was launched.
    public let status: BookSyncStatus?
    /// By its record; what `status` says goes before.
    public let syncs: Bool
    public let isThere: Bool
    public init(folder: URL, resolved: URL? = nil, bookID: String?, title: String, status: BookSyncStatus?, syncs: Bool, isThere: Bool = true) {
        (self.folder, self.resolved, self.bookID, self.title, self.status, self.syncs, self.isThere) = (folder, resolved ?? folder, bookID?.lowercased(), title, status, syncs, isThere)
    }
}

public enum BookList {
    /// The books of this Mac first, those that need the user before the others; then what only the storage has, the latest first. `remote`: nil while it is not known.
    /// Deleted books are not listed, unless this Mac has one.
    public static func rows(_ local: [LocalSyncedBook], _ remote: [SyncRemote.Listing]?, downloads: [String: SyncProgress?], place: String, day: (String) -> String = Self.day) -> [SyncedBookRow] {
        let listings = Dictionary((remote ?? []).map { ($0.book.bookID, $0) }) { first, _ in first }
        let here = local.map { book in row(book, book.bookID.flatMap { listings[$0] }) }
        let known = Set(local.compactMap(\.bookID))
        let there = (remote ?? []).compactMap { listing -> SyncedBookRow? in
            guard !known.contains(listing.book.bookID) else { return nil }
            if case .deleted = listing.book.state { return nil }
            return row(listing, downloads, place, day)
        }
        func rank(_ row: SyncedBookRow) -> Int { row.needsUser ? 0 : 1 }
        return here.sorted { rank($0) != rank($1) ? rank($0) < rank($1) : $0.title.localizedStandardCompare($1.title) == .orderedAscending } + there
    }

    private static func row(_ book: LocalSyncedBook, _ listing: SyncRemote.Listing?) -> SyncedBookRow {
        let state = book.status?.state, isOn = state.flatMap(SyncWords.syncs) ?? book.syncs
        var (status, needsUser) = words(book.status, book.syncs), actions: [SyncedBookRow.Action] = []
        if !book.isThere { (status, needsUser, actions) = ("Not found", true, [.forget]) } else {
            switch state {
            case .deleted?: actions = [.syncAgain, .keepHere]
            case .diverged?: actions = [.resolve, .stop]
            default: actions = [isOn ? .stop : .start]
            }
            actions += [.open, .showInFinder]
        }
        if case .synced? = listing?.book.state, book.isThere { actions.append(.delete) }
        return SyncedBookRow(id: book.bookID ?? book.folder.path, bookID: book.bookID, folder: book.folder, resolved: book.resolved, title: book.title.isEmpty ? book.folder.deletingPathExtension().lastPathComponent : book.title,
                             place: book.isThere ? "On this Mac" : "Not found on this Mac", status: status, needsUser: needsUser, isBusy: book.status?.isSyncing == true || book.status?.sending != nil,
                             isOn: book.isThere ? isOn : nil, actions: actions, listing: listing)
    }
    private static func row(_ listing: SyncRemote.Listing, _ downloads: [String: SyncProgress?], _ place: String, _ day: (String) -> String) -> SyncedBookRow {
        let id = listing.book.bookID, download = downloads[id]
        var status = listing.updatedAt.isEmpty ? "" : "Updated " + day(listing.updatedAt), actions = [SyncedBookRow.Action.download, .delete], whereItIs = "Only in “\(place)”"
        if listing.book.state == .newer { (status, actions) = ("Needs an update", []) }
        if let download {
            (whereItIs, actions) = ("Downloading to this Mac", [.cancelDownload])
            status = download.map { $0.total > 0 ? "Downloading \($0.done) of \($0.total)" : "Downloading…" } ?? "Downloading…"
        }
        return SyncedBookRow(id: id, bookID: id, folder: nil, resolved: nil, title: listing.title.isEmpty ? "Untitled" : listing.title, place: whereItIs, status: status, needsUser: false, isBusy: download != nil,
                             isOn: nil, actions: actions, listing: listing)
    }

    static func words(_ status: BookSyncStatus?, _ syncs: Bool) -> (String, needsUser: Bool) {
        guard let status else { return (syncs ? "Not synced yet" : "Not syncing", false) }
        if let sending = status.sending, sending.total > 0 { return ("Uploading \(sending.done) of \(sending.total)", false) }
        if status.isSyncing { return ("Syncing…", false) }
        let words: String
        switch status.state {
        case .inSync: words = status.originalsHaveNoRoom ? "Sync storage full" : status.hasEdits ? "Changes to send" : "Up to date"
        case .notYetKnown: words = "Not synced yet"
        case .waitingForUser: words = "Changes waiting"
        case .waitingForNetwork: words = "Waiting for network"
        case .remoteBehind: words = "Still arriving"
        case .convertedElsewhere: words = "Converted on another Mac"
        case .diverged: words = "Changed on two Macs"
        case .deleted: words = "Removed on another Mac"
        case .stuck, .templateMissing: words = "Sync stopped"
        case .needsUpdate: words = "Needs an update"
        case .question: words = "Which book is this?"
        case .signInNeeded: words = "Sign-in needed"
        case .storageFull: words = "Sync storage full"
        case .unavailable, .failed: words = "Cannot sync now"
        case .off(.otherRemote): words = "Synced elsewhere"
        case .off(.otherAccount): words = "Another account"
        case .off(.neverStarted), .off(.stopped): words = "Not syncing"
        }
        return (words, status.state.needsUser)
    }
    /// The line above the list: “3 books in sync storage · 1 transferring · 1 needs attention”.
    public static func summary(_ rows: [SyncedBookRow]) -> String {
        let stored = rows.filter { $0.listing?.book.state == .synced }.count, busy = rows.filter(\.isBusy).count, waiting = rows.filter(\.needsUser).count
        return ([stored == 1 ? "1 book in sync storage" : "\(stored) books in sync storage"] + (busy > 0 ? ["\(busy) transferring"] : [])
            + (waiting > 0 ? [waiting == 1 ? "1 needs attention" : "\(waiting) need attention"] : [])).joined(separator: " · ")
    }
    public static func day(_ time: String) -> String { SyncTime.date(time)?.formatted(date: .abbreviated, time: .omitted) ?? "" }
}

/// What books take up on the storage, and what Clean Up would free, in words.
public enum StorageWords {
    /// As the Finder and iCloud show it: decimal units, one decimal from MB on.
    public static func size(_ bytes: Int) -> String {
        if bytes < 1000 { return "\(bytes) bytes" }
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(bytes) / 1000, unit = 0
        while value >= 1000, unit < units.count - 1 { (value, unit) = (value / 1000, unit + 1) }
        let rounded = unit == 0 ? value.rounded() : (value * 10).rounded() / 10
        return (rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)) + " " + units[unit]
    }
    public static func parts(_ usage: SyncRemote.Usage) -> String {
        let rest = usage.bytes - usage.originals - usage.previews - usage.covers
        let parts = [("Previews", usage.previews), ("Originals", usage.originals), ("Covers", usage.covers), ("Texts, files and history", rest)]
        return ([size(usage.bytes)] + parts.filter { $0.1 > 0 }.map { $0.0 + ": " + size($0.1) }).joined(separator: "\n")
    }
    public static func plan(_ plan: CleanUpPlan) -> String {
        let books = plan.books.filter { !$0.isDeleted }.count, deleted = plan.books.count - books, unread = plan.skipped.values.filter { $0 != .inUse }.count, inUse = plan.skipped.count - unread
        var skipped = ""
        if inUse > 0 { skipped += " " + (inUse == 1 ? "1 book is left as it is: changes of it were just sent" : "\(inUse) books are left as they are: changes of them were just sent") + ", or are still to be." }
        if unread > 0 { skipped += " " + (unread == 1 ? "1 book is left as it is" : "\(unread) books are left as they are") + ": what " + (unread == 1 ? "it uses" : "they use") + " cannot be read now." }
        guard plan.objects > 0 else { return "There is nothing to clean up." + skipped }
        var parts: [String] = []
        if books > 0 { parts.append("originals, previews and covers unused for a week in " + (books == 1 ? "1 book" : "\(books) books")) }
        if deleted > 0 { parts.append("what is left of " + (deleted == 1 ? "1 deleted book" : "\(deleted) deleted books")) }
        return "Clean Up can free " + size(plan.bytes) + ": " + parts.joined(separator: ", and ") + "." + skipped
    }
    /// nil when there is nothing to ask about.
    public static func question(_ plan: CleanUpPlan, _ place: String) -> SyncQuestion? {
        guard plan.objects > 0 else { return nil }
        return SyncQuestion(message: "Clean up “\(place)”?", detail: self.plan(plan) + " They are deleted for every Mac. Every book’s text, files and history stay.", buttons: ["Clean Up", "Cancel"], destructive: 0)
    }
    public static func freed(_ bytes: Int) -> String { bytes > 0 ? "Freed \(size(bytes))." : "Nothing was deleted: the books use everything they store by now." }
}
