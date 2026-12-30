import Foundation
import ImageFlowAgents
import ImageFlowBookCore
import ImageFlowSync
import ImageFlowSyncSchedule
import ImageFlowSyncSetup

/// The sync of one open book, for the tools of agents.
public struct BookSyncAccess: Sendable {
    /// What the app knows beside the scheduler. `place`: what the user calls the storage, nil while sync is off. `syncs`: whether the book is one that syncs on this Mac, as far as that was ever known.
    public struct Facts: Sendable {
        let place: String?, syncs: Bool, isAutomatic: Bool
        public init(place: String?, syncs: Bool, isAutomatic: Bool) { (self.place, self.syncs, self.isAutomatic) = (place, syncs, isAutomatic) }
    }
    let scheduler: SyncScheduler, id: OpenBookID, resolver: ConflictResolver
    let facts: @Sendable () async -> Facts, tookIn: @Sendable (ConflictResolver.Decision) async -> Void
    /// `resolver`: the one that the book's window uses, too, or the user and an agent could both decide. `tookIn`: told of each decision of an agent that is in the book when its call ends
    /// (`Decision.isInBook`), whatever the agent is answered; of one that had to wait `ConflictResolver.goOnWithDecision` says it.
    public init(_ scheduler: SyncScheduler, _ id: OpenBookID, _ resolver: ConflictResolver, facts: @escaping @Sendable () async -> Facts, tookIn: @escaping @Sendable (ConflictResolver.Decision) async -> Void) {
        (self.scheduler, self.id, self.resolver, self.facts, self.tookIn) = (scheduler, id, resolver, facts, tookIn)
    }
}

/// `sync` in the answers of `list_books`, `inspect_book` and `resolve_sync_conflicts`: `agentSyncState` of desktop/agent-sync.ts, whose words docs/mcp.md has. What this app tells apart and
/// Electron does not is the nearest of them, with the reason in `detail`.
struct AgentSyncState {
    enum Name: String {
        case inSync = "in-sync", toFetch = "to-fetch", toSend = "to-send", diverged, arriving, interrupted, needsUpdate = "needs-update", unavailable, removed, syncing, unknown
    }
    let name: Name, detail: String?
    static let convertedElsewhere = "Another Mac saved this book in a new format, and this Mac has changes of its own. They sync once this book is converted, too. Ask the user to click “Converted on another Mac” in the status bar."
    private let status: BookSyncStatus, isAutomatic: Bool

    /// nil for a book that does not sync here. `isAsSynced`: nothing waits to be sent, as `SyncScheduler.isAsSynced` says it: the status may hear of an edit later. `decisionWaits`: what was decided about its conflicts is still to be carried out.
    init?(_ status: BookSyncStatus, _ facts: BookSyncAccess.Facts, isAsSynced: Bool, decisionWaits: Bool) {
        guard facts.place != nil else { return nil }
        if case .unavailable = status.state, !facts.syncs { return nil }
        guard let (name, detail) = Self.words(status, isAsSynced) else { return nil }
        (self.status, isAutomatic) = (status, facts.isAutomatic)
        if status.isSyncing { (self.name, self.detail) = (.syncing, nil) } else if name == .diverged, decisionWaits {
            (self.name, self.detail) = (name, (detail ?? "") + " A choice was made, and is carried out as soon as it can be.")
        } else { (self.name, self.detail) = (name, detail) }
    }
    private static func words(_ status: BookSyncStatus, _ isAsSynced: Bool) -> (Name, String?)? {
        switch status.state {
        case .off: return nil
        case .notYetKnown: return (.unknown, nil)
        case .inSync: return (isAsSynced ? .inSync : .toSend, nil)
        case .storageFull: return (.toSend, "There is no room for this book’s changes in the sync storage. They are saved on this Mac.")
        case .waitingForUser: return (.toFetch, "Changes from another Mac wait until the user has finished what is open in this book.")
        case .diverged(let divergence): return (.diverged, divergence.detail)
        case .remoteBehind: return (.arriving, nil)
        case .stuck(let cause, _): return (.interrupted, cause.localizedDescription)
        case .templateMissing: return (.interrupted, SyncEngineError.templateMissing.localizedDescription)
        case .needsUpdate: return (.needsUpdate, nil)
        case .deleted: return (.removed, nil)
        case .unavailable(let reason): return (.unavailable, reason)
        case .failed(let reason): return (.unavailable, reason)
        case .waitingForNetwork: return (.unavailable, "This Mac is offline.")
        case .signInNeeded: return (.unavailable, "The user has to sign in to iCloud in System Settings.")
        case .convertedElsewhere: return (.unavailable, Self.convertedElsewhere)
        case .question: return (.unavailable, "ImageFlow has to know first whether this folder is the book it knows, or a copy. Ask the user to click “Which book is this?” in the status bar.")
        }
    }

    /// The conflicts that `value` lists.
    var divergence: SyncDivergence? {
        guard name == .diverged, case .diverged(let divergence) = status.state else { return nil }
        return divergence
    }
    /// What to tell an agent that writes now, in Electron's words; nil when there is nothing to say.
    var noticeForWrite: String? {
        let toFetch = "This book has changes to fetch from another Mac."
        switch name {
        case .diverged: return "This book has conflicting edits on two Macs, so it does not sync by itself. Call resolve_sync_conflicts (start with dryRun: true) or ask the user to choose File → Sync → Sync Now to merge changes and resolve the conflicts."
        case .toFetch where !isAutomatic: return toFetch + " Sync automatically is off, so ImageFlow did not take them. Saving now makes the book differ on two Macs; ask the user to sync first (File → Sync → Sync Now)."
        case .toFetch: return toFetch + " ImageFlow could not take them now; it takes them once it can."
        default: return nil
        }
    }
    var value: AgentValue {
        var fields: [(ExactString, Value)] = [("state", .text(ExactString(name.rawValue))), ("automatic", .bool(isAutomatic))]
        for (key, date) in [("checked", status.lastLooked), ("lastPull", status.lastTook), ("lastPush", status.lastSent)] {
            if let date { fields.append((ExactString(key), .text(ExactString(SyncTime.text(date))))) }
        }
        if let detail { fields.append(("detail", .text(ExactString(detail)))) }
        let conflicts = (divergence?.conflicts ?? []).compactMap { try? AgentValue(encoding: ResolveSyncConflictsResult.Conflict($0, winner: $0.winner)).value }
        if !conflicts.isEmpty { fields.append(("conflicts", .list(conflicts))) }
        return AgentValue(.record(AgentFailure.record(fields)))
    }
}

extension SyncDivergence {
    /// `formatMergeConflicts` of src/sync-merge.ts: at most three places.
    var places: String {
        let shown = conflicts.prefix(3).map(\.label).joined(separator: "; ")
        return conflicts.count > 3 ? shown + "; and \(conflicts.count - 3) more" : shown
    }
    var detail: String {
        switch reason {
        case .conflicts: return "Conflicting edits: " + places + "."
        case .noCommonVersion: return "It is not known what this Mac’s version and the synced one began with, so they cannot be merged."
        case .notMergeable(let why): return "The two versions cannot be merged structurally (" + why + ")."
        }
    }
}

extension ResolveSyncConflictsResult.Conflict {
    /// `toAgentConflict` of desktop/agent-sync.ts.
    init(_ conflict: MergeConflict, winner: MergeSide) {
        self.init(id: conflict.id, kind: Kind(rawValue: conflict.kind.rawValue)!, location: conflict.location, label: conflict.label, localSummary: conflict.localSummary,
                  remoteSummary: conflict.remoteSummary, winner: winner == .local ? .local : .remote)
    }
}
extension AgentSyncSide { var side: MergeSide { self == .local ? .local : .remote } }
