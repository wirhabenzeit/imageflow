import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowLocations

/// Edits, Undo and Redo: each takes its turn in `edits`, and is committed in memory.
extension BookSession {
    /// Has the rules carry out `edit` and commits what they return as a new revision, in memory. `revision` is the one
    /// the caller chose the edit against: if the book has moved on by the time it is the edit's turn, it is refused.
    ///
    /// Returns when the edit is committed, whatever the disk does; the session saves it later.
    public func apply(_ edit: BookEdit, basedOn revision: BookRevision, context: RulesContext = RulesContext(), terms: EditTerms = EditTerms()) async throws -> BookCommit {
        try await converted()
        return try await editing {
            guard isCurrent(revision) else { throw BookError.staleRevision }
            let (rules, snapshot) = (self.rules, self.snapshot)
            let (change, origin) = try await ask {
                let change = try await rules.apply(edit, to: snapshot, context: context)
                return (change, try await terms.origin(change.report))
            }
            try terms.mayCommit()
            return try commit(change, origin: origin) { history, step in
                guard change.undoable else { return }
                var step = step
                step.run = terms.run
                history.record(step)
            }
        }
    }

    /// nil when there is nothing to undo. `revision` is the book the caller saw: if it has moved on by the time it is the step's turn, the step is
    /// refused, since it might be another one than the caller meant. nil takes back whatever came last.
    public func undo(basedOn revision: BookRevision? = nil, context: RulesContext = RulesContext()) async throws -> BookCommit? { try await take(.undo, revision, context) }
    public func redo(basedOn revision: BookRevision? = nil, context: RulesContext = RulesContext()) async throws -> BookCommit? { try await take(.redo, revision, context) }

    private func take(_ direction: BookStep.Direction, _ revision: BookRevision?, _ context: RulesContext) async throws -> BookCommit? {
        if history.next(direction) != nil { try await converted() }
        return try await editing {
            guard revision.map(isCurrent) != false else { throw BookError.staleRevision }
            guard var step = history.next(direction) else { return nil }
            let left = step.edits(direction == .undo ? .redo : .undo)
            let target = step.edits(direction).applied(to: snapshot.documents)
            step.moved = places.moves(in: target, from: left.applied(to: snapshot.documents)) { path in
                path.hasPrefix("/") || target[path] != nil || snapshot.resources[path] != nil && !leaving.contains(path)
            }
            // The step may be from before the book had its id, which stays.
            let untouched = left.allSatisfy { path, edit in
                guard case .write(let bytes) = edit else { return snapshot.documents[path] == nil }
                return snapshot.documents[path] == bytes || path == BookPath.project && snapshot.documents[path] == keepingID(bytes)
            }
            // What an import copied into the book stays listed, as its file stays in the folder.
            let unlists = direction == .undo && !step.takesSourcesBack && !step.undo.keys.filter(BookPath.manifests.contains).isEmpty
                && !BookFormat.sources(snapshot.documents).isSubset(of: BookFormat.sources(target))
            let change = untouched && !unlists && step.moved.isEmpty ? BookChange(edits: step.edits(direction), label: step.label)
                : try await replay(step, direction, context)
            let name = (direction == .undo ? "Undo " : "Redo ") + step.label
            return try commit(change, taking: true, returning: step.held(direction), recordedAs: name) { history, _ in
                history.move(direction)
                if direction == .undo { bringBack(step.dropped) } else { drop(step.dropped) }
            }
        }
    }

    private func replay(_ step: BookStep, _ direction: BookStep.Direction, _ context: RulesContext) async throws -> BookChange {
        let (rules, snapshot) = (self.rules, self.snapshot)
        return try await ask { try await rules.replay(step, direction, on: snapshot, context: context) }
    }

    public enum Version: Sendable { case saved, opened }

    /// Goes back to the book as it is on disk, or as it was when it was opened, as a step of Undo. nil when it is that way
    /// already. From the opened book the rules decide what stays (`BookRules.replay`): photos added since stay listed.
    public func revert(to version: Version, context: RulesContext = RulesContext()) async throws -> BookCommit? {
        try await converted()
        // What is saved is known only when no save is under way.
        guard version == .saved else { return try await reverting(to: version, context) }
        return try await withFiles { try await reverting(to: version, context) }
    }

    private func reverting(to version: Version, _ context: RulesContext) async throws -> BookCommit? {
        return try await editing {
            if let change = outside?.change { throw BookError.unresolvedConflict(change.paths) }
            let target = version == .saved ? disk.documents : opened
            let paths = changes(from: snapshot.documents, to: target)
            guard !paths.isEmpty else { return nil }
            func edits(_ documents: [String: Data]) -> [String: FileEdit] {
                Dictionary(uniqueKeysWithValues: paths.map { ($0, documents[$0].map(FileEdit.write) ?? .remove) })
            }
            var step = BookStep(label: version == .saved ? "Revert to Saved" : "Revert to Last Opened", undo: edits(target), redo: edits(snapshot.documents))
            step.after = snapshot.held
            // On disk the sources are where the book there says.
            if version == .opened { step.moved = places.moves(in: target, from: nil) { _ in false } }
            let change = version == .saved ? BookChange(edits: step.undo, label: step.label) : try await replay(step, .undo, context)
            return try commit(change) { history, step in history.record(step) }
        }
    }

    /// `returning`: the book a step of Undo leads back to, if nothing else has changed since.
    /// `recordedAs`: the name in the history of saves, if it is another than the step's.
    private func commit(_ change: BookChange, taking: Bool = false, returning: HeldBook? = nil, origin: BookCheckpoint.Origin = .app, recordedAs name: String? = nil,
                        _ remember: (inout BookHistory, BookStep) -> Void) throws -> BookCommit {
        // Legacy manifests came from outside after `converted` had looked.
        guard !(converts && isLegacy) else { throw BookError.staleRevision }
        let before = snapshot
        var documents = before.documents
        var undo: [String: FileEdit] = [:], redo: [String: FileEdit] = [:]
        for (path, edit) in change.edits {
            var bytes: Data?
            if case .write(let data) = edit { bytes = data }
            if path == BookPath.project { bytes = bytes.map(keepingID) }
            guard bytes != documents[path] else { continue }
            try check(path, bytes)
            undo[path] = documents[path].map(FileEdit.write) ?? .remove
            redo[path] = bytes.map(FileEdit.write) ?? .remove
            documents[path] = bytes
        }
        if !BookPath.manifests.isDisjoint(with: redo.keys) {
            do { try BookFormat.check(documents) } catch { throw BookError.invalidChange(error.localizedDescription) }
        }
        try checkNames(redo.keys.filter { before.documents[$0] == nil }, in: documents)
        if !redo.isEmpty {
            documents[BookPath.project] = documents[BookPath.project].map(keepingID)
            let wasLegacy = isLegacy
            publish(documents, before.resources, [change.held, returning])
            // The rules write no older format than they are given.
            if !wasLegacy { format = (snapshot.revision, false) }
            if !change.undoable { places.moved(from: before.documents, to: documents) }
        }
        // Undo and Redo are taken even if the book is that way already.
        if taking || !redo.isEmpty {
            var step = BookStep(label: String(change.label.prefix(160)), undo: undo, redo: redo)
            (step.before, step.after) = (before.held, snapshot.held)
            step.takesSourcesBack = change.takesSourcesBack
            remember(&history, step)
        }
        var checkpoint: BookCheckpoint?
        if !BookPath.manifests.isDisjoint(with: Self.differing(before.documents, snapshot.documents)) {
            checkpoint = BookCheckpoint(name ?? change.label, origin, before: before, after: snapshot, digest: digest)
            unrecorded.append(checkpoint!)
            if unrecorded.count > Self.maximumUnrecorded { unrecorded.removeFirst() }
        }
        // The edit may have ended a conflict.
        if !redo.isEmpty, let outside { reconcile(outside.found, outside.change.problem) }
        changed(edited: !redo.isEmpty)
        return committed(before, redo.keys.sorted(), change.report, checkpoint: checkpoint?.id)
    }

    /// After `changed`, which counts the state.
    func committed(_ before: BookSnapshot, _ paths: [String], _ report: EditReport = EditReport(), checkpoint: String? = nil) -> BookCommit {
        BookCommit(before: before, snapshot: snapshot, paths: paths, report: report, history: history.state, number: updateReport.number, checkpoint: checkpoint)
    }

    /// The `bookId` is not the rules' to change, nor Undo's, nor another program's while the book is open: the state on
    /// this Mac belongs to it.
    func keepingID(_ project: Data) -> Data {
        guard let bookID else { return project }
        return named.answer(to: Named(id: bookID, project: project)) { BookFormat.with(id: $0.id, $0.project) }
    }

    /// After `bookID` changed: edits that wait for a save get the new one. `always`: also when nothing waits; `write(savingID:)` saves it then.
    func renewID(always: Bool = false) {
        guard always || !unsaved.isEmpty, let project = snapshot.documents[BookPath.project], keepingID(project) != project else { return }
        var documents = snapshot.documents
        documents[BookPath.project] = keepingID(project)
        publish(documents, snapshot.resources)
        say(.reloaded(snapshot.revision, paths: [BookPath.project]))
    }

    private func check(_ path: String, _ bytes: Data?) throws {
        guard BookPath.isDocument(path) else { throw BookError.invalidChange("The rules may not write \(path).") }
        guard bytes != nil || !BookPath.manifests.contains(path) else { throw BookError.invalidChange("A book cannot be without \(path).") }
        guard (bytes?.count ?? 0) <= BookPath.maximumSize(path) else { throw BookError.invalidChange("\(path) is too large.") }
    }

    /// Refuses names that a volume which ignores case would take for one another, or for a folder. A text whose own name
    /// only changes its case is no such thing.
    private func checkNames(_ added: [String], in documents: [String: Data]) throws {
        guard !added.isEmpty else { return }
        let files = Array(documents.keys) + Array(snapshot.resources.keys)
        let byName = Dictionary(grouping: files, by: BookPath.folded)
        let folders = Dictionary(grouping: Set((files + Array(snapshot.documents.keys)).flatMap(BookPath.folders)), by: BookPath.folded)
        for path in added {
            let folded = BookPath.folded(path)
            var other: String? = byName[folded]?.first { $0 != path }
            if other == nil { other = folders[folded]?.first }
            for parent in BookPath.folders(of: path) where other == nil {
                let name = BookPath.folded(parent)
                other = byName[name]?.first ?? folders[name]?.first { $0 != parent }
            }
            if let other {
                throw BookError.invalidChange("The book cannot have both \(path) and \(other).")
            }
        }
    }

    /// Whoever calls this calls `changed` before anybody else gets a turn of the actor.
    /// `held`: books that these documents may be. That of the present book and the one that was read last to look at a change are tried, too.
    func publish(_ documents: [String: Data], _ resources: [String: FileStamp], _ held: [HeldBook?] = []) {
        let paths = Self.differing(documents, snapshot.documents).union(Self.differing(resources, snapshot.resources))
        untold = (untold?.before ?? snapshot, paths.union(untold?.paths ?? []))
        if !paths.isDisjoint(with: BookPath.manifests) { places.follow(documents) }
        snapshot = BookSnapshot(revision: .next(), folder: snapshot.folder, bookID: bookID, documents: documents, resources: resources, held: held + [snapshot.held, validated])
        validated = nil
    }
}
