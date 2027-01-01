import Foundation
import ImageFlowConcurrency
import ImageFlowPageChannel

/// The backups of what is typed on the sheets of an open book and is not in it yet: one for all its windows, so none of them writes over what was typed in another. Whatever ends an editor
/// without saving (its renderer, the app, Discard) leaves one, and the field offers it when it is opened again.
///
/// Every text that the page reports is here at once. Writing the file follows a moment later and off the main thread, and `flush` does not wait for that moment: so a page that ends, a window
/// that closes and the app that quits lose nothing. A file that cannot be written is tried again, and the backups stay here until it is.
@MainActor
public final class BookDrafts {
    /// How the file is read and written.
    public struct Disk: Sendable {
        public var load: @Sendable (URL) -> InlineDraftStore
        public var save: @Sendable (InlineDraftStore, URL) throws -> Void
        public init(load: @escaping @Sendable (URL) -> InlineDraftStore = { .load(from: $0) }, save: @escaping @Sendable (InlineDraftStore, URL) throws -> Void = { try $0.save(to: $1) }) {
            (self.load, self.save) = (load, save)
        }
    }
    private struct Opening: Equatable { let field: String, session: String }

    private let folder: URL?, disk: Disk, delay: Duration, patience: [Duration], now: () -> Date
    private var file: URL?
    private var store = InlineDraftStore()
    /// The field that is open in each window.
    private var openings: [ObjectIdentifier: Opening] = [:]
    /// By session, what the book has of its text. An editor still shows that for a moment after it has saved.
    private var saved: [String: String] = [:]
    /// Counts the changes, and which of them the file has.
    private var changes = 0, written = 0
    private var due: Task<Void, Never>?
    private var writing = OneByOne()
    private var failures = 0

    /// Told once when the backups cannot be written, and not again before they could be.
    public var onProblem: ((any Error) -> Void)?
    /// Whether the file has all there is here.
    public var isWritten: Bool { written == changes }

    /// `folder`: where the files of all books are; nil to keep the backups only as long as the book is open. `delay`: how long a change waits for the next. `patience`: after how long a file that
    /// could not be written is tried again; the last of them counts for all further times.
    public init(folder: URL?, disk: Disk = Disk(), delay: Duration = .milliseconds(300), patience: [Duration] = [.seconds(1), .seconds(5), .seconds(30)], now: @escaping () -> Date = Date.init) {
        (self.folder, self.disk, self.delay, self.patience, self.now) = (folder, disk, delay, patience, now)
    }

    /// The book is open: these are its backups. Only the first time, as what other windows have typed since is newer than the file.
    public func open(key: String) {
        guard let folder, file == nil else { return }
        let file = InlineDraftStore.file(in: folder, bookKey: key)
        self.file = file
        InlineDraftStore.removeExpired(in: folder)
        store = disk.load(file)
    }

    // MARK: What is typed

    /// The text that the editor of this window has now.
    public func typed(_ draft: EditBarDraft, in window: AnyObject) {
        let opening = Opening(field: draft.field, session: draft.session), id = ObjectIdentifier(window)
        if openings[id] != opening {
            closed(in: window)
            openings[id] = opening
        }
        // The text that it opened with, or that was saved, needs no backup.
        guard draft.text != draft.before, saved[draft.session] != draft.text else { return remove(draft.field) { $0.session == draft.session } }
        if let known = store.drafts[draft.field]?.first(where: { $0.session == draft.session }), known.text == draft.text, known.before == draft.before { return }
        store.put(InlineDraft(session: draft.session, text: draft.text, before: draft.before, at: now().timeIntervalSince1970 * 1000), in: draft.field)
        changed()
    }
    /// The window has no text open any more. What was typed and not saved is offered from here on.
    public func closed(in window: AnyObject) {
        guard let opening = openings.removeValue(forKey: ObjectIdentifier(window)) else { return }
        saved[opening.session] = nil
        if !isWritten { write() }
    }
    /// Prepare before submitting an edit and call the result only after it succeeds. Only drafts already closed when the save began
    /// are superseded. Another window can type and close its editor while this one waits for the book or the page.
    public func onSave(_ draft: EditedDraft, text: String) -> @MainActor () -> Void {
        let open = Set(openings.values.map(\.session))
        let superseded = store.drafts[draft.field]?.filter { !open.contains($0.session) && $0.session != draft.session } ?? []
        return { [self] in
            if openings.values.contains(where: { $0.session == draft.session }) { saved[draft.session] = text }
            remove(draft.field) { $0.session == draft.session ? $0.text == text : superseded.contains($0) }
        }
    }

    /// The newest text typed into this field that is not in the book, for an editor that opened with `current`. Not one that is still open, in this window or another.
    public func recoverable(_ field: String, current: String) -> InlineDraft? {
        let open = Set(openings.values.map(\.session))
        return store.drafts[field]?.first { !open.contains($0.session) && $0.text != current }
    }
    /// The user has taken it or wants none of it.
    public func forget(_ draft: InlineDraft, of field: String) { remove(field) { $0 == draft } }

    private func remove(_ field: String, where isGone: (InlineDraft) -> Bool) {
        guard store.drafts[field]?.contains(where: isGone) == true else { return }
        store.remove(from: field, where: isGone)
        changed()
    }

    // MARK: The file

    private func changed() {
        changes += 1
        guard due == nil else { return }
        schedule(after: failures == 0 ? delay : wait)
    }
    private var wait: Duration { patience.isEmpty ? delay : patience[min(max(failures, 1), patience.count) - 1] }
    private func schedule(after time: Duration) {
        due = Task { [weak self] in
            guard (try? await Task.sleep(for: time)) != nil, let self, !Task.isCancelled else { return }
            due = nil
            write()
        }
    }

    /// Writes what the file does not have, behind what is being written. Keeps the object until that is done.
    @discardableResult
    private func write() -> Task<Bool, Never> {
        due?.cancel()
        due = nil
        return writing.add { [self] in
            guard let file, !isWritten else { return true }
            let (state, number, disk) = (store, changes, disk)
            do {
                try await offMain { try disk.save(state, file) }
                (written, failures) = (number, 0)
                return true
            } catch {
                failures += 1
                if failures == 1 { onProblem?(error) }
                if due == nil { schedule(after: wait) }
                return false
            }
        }
    }
    /// Returns when the file has all that was typed until now; false if it could not be written. That is tried again as long as the book is open.
    @discardableResult
    public func flush() async -> Bool { await write().value }
}
