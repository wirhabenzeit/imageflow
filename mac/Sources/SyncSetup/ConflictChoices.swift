import Foundation
import ImageFlowBookCore
import ImageFlowSync

/// What the user chooses while a divergence is on the screen (src/SyncConflictDialog.tsx): a side for each conflict, and whether this Mac's version is kept beside the book.
public struct ConflictChoices: Sendable {
    public private(set) var divergence: SyncDivergence
    public private(set) var sides: [String: MergeSide]
    public var keepsCopy: Bool

    /// Begins with what a merge would do by itself.
    public init(_ divergence: SyncDivergence) {
        self.divergence = divergence
        sides = Dictionary(divergence.conflicts.map { ($0.id, $0.winner) }) { first, _ in first }
        keepsCopy = divergence.suggestsCopy
    }
    /// An answer for each conflict by its name: a default alone leaves an item that one side has edited and the other deleted, whichever side it names.
    public init(_ divergence: SyncDivergence, everywhere side: MergeSide) {
        self.init(divergence)
        choose(side)
    }

    public mutating func choose(_ side: MergeSide, for conflict: MergeConflict.ID) { if sides[conflict] != nil { sides[conflict] = side } }
    public mutating func choose(_ side: MergeSide) { for id in sides.keys { sides[id] = side } }
    /// The side that is chosen for all; nil when it is not one.
    public var everywhere: MergeSide? {
        let all = Set(sides.values)
        return all.count == 1 ? all.first : nil
    }

    /// Whether a text or file of this Mac leaves the book with these choices, or gives way to another.
    public var givesUpContent: Bool { divergence.conflicts.contains { ($0.isFileConflict || $0.givesUpFile) && sides[$0.id] == .remote } }

    /// The same choices for the divergence as it is now. What was not there before, or was something else, begins as in `init`.
    public func carried(to now: SyncDivergence) -> ConflictChoices {
        var next = ConflictChoices(now)
        for conflict in now.conflicts where divergence.conflicts.contains(where: { $0.isSame(as: conflict) }) { next.sides[conflict.id] = sides[conflict.id] }
        if now.suggestsCopy == divergence.suggestsCopy { next.keepsCopy = keepsCopy }
        return next
    }
    /// Whether nothing speaks against the choices yet. Some conflicts only come up because of a choice, and are not in a divergence that was found without: those `merge(for:)` has the
    /// engine look at, as it merges.
    ///
    /// Every conflict of `now` was among those the choices are of, and both versions still have there what they had then; or it is the very same. What else has changed in them takes nothing from the choices.
    public func decides(_ now: SyncDivergence) -> Bool {
        guard case .conflicts(let conflicts) = now.reason else { return false }
        return now.id == divergence.id || conflicts.allSatisfy { conflict in divergence.conflicts.contains { $0.isSame(as: conflict) } }
    }
    /// For the engine. If `now` is another divergence than the choices are of, each holds only for what it was about.
    func merge(for now: SyncDivergence) -> MergeChoices {
        var merge = MergeChoices(byID: Dictionary(uniqueKeysWithValues: sides.map { (ExactString($0), $1) }))
        if now.id != divergence.id { merge.seen = Dictionary(divergence.conflicts.map { (ExactString($0.id), $0.content) }) { first, _ in first } }
        return merge
    }
}

extension MergeConflict: Identifiable {}
extension MergeConflict {
    func isSame(as other: MergeConflict) -> Bool {
        !content.isEmpty && (id, content) == (other.id, other.content)
    }
    /// What the list says beside the place.
    public var badge: String? {
        switch kind {
        case .templateFile: return "Template"
        case .textContent: return "Markdown"
        case .fileContent: return "File"
        case .spreadOrder: return "Order"
        case .spreadDeleteEdit: return "Deleted"
        case .photo: return "Photo"
        case .cover: return "Cover"
        default: return nil
        }
    }
}

/// The words of the sheet.
public struct ConflictWords: Equatable, Sendable {
    public let title: String, explanation: String
    /// When the version of the other Mac was sent, and by whom.
    public let origin: String
    /// Whether a choice for each conflict is offered. Without, there is only `keepBoth`.
    public let canMerge: Bool
    /// The versions on the remote to choose from for `keepBoth`, the latest first; empty when there is only one.
    public let versions: [Version]
    public struct Version: Equatable, Sendable { public let id: String, text: String }

    /// `isNew`: the user has decided about another state of these versions, and what is shown now is what is left or has changed.
    public init(_ divergence: SyncDivergence, isNew: Bool = false, time: (Date) -> String = { $0.formatted(.dateTime.month(.abbreviated).day().hour(.twoDigits(amPM: .abbreviated)).minute()) }) {
        let count = divergence.conflicts.count, latest = divergence.versions.last, change = isNew ? "The book has changed meanwhile, so this is to be decided now. " : ""
        func words(_ version: SyncDivergence.Version) -> String { (version.mac ?? "Other Mac") + " synced" + (version.savedAt.map { " " + time($0) } ?? "") }
        origin = latest.map(words) ?? ""
        versions = divergence.versions.count < 2 ? [] : divergence.versions.reversed().map { Version(id: $0.id, text: words($0) + ($0.title.isEmpty ? "" : " · “\($0.title)”")) }
        switch divergence.reason {
        case .conflicts:
            (title, canMerge) = ("Resolve " + (count == 1 ? "sync conflict" : "\(count) sync conflicts"), true)
            explanation = change + "Non-conflicting edits from both Macs merge automatically. Choose which version to keep for \(count == 1 ? "this conflict" : "each conflict")."
        case .noCommonVersion:
            (title, canMerge) = ("The versions cannot be merged", false)
            explanation = change + "ImageFlow does not know what this Mac’s version and the synced one began with, so it cannot join them. Keep both: this Mac’s version is saved as a book of its own beside this one, and this book becomes the synced version."
        case .notMergeable(let why):
            (title, canMerge) = ("The versions cannot be merged", false)
            explanation = change + "Joined, they would not make a book that opens: \(why) Keep both: this Mac’s version is saved as a book of its own beside this one, and this book becomes the synced version."
        }
    }
}
