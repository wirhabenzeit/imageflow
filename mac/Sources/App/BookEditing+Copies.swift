import Foundation
import ImageFlowBook
import ImageFlowEditing
import ImageFlowPictures

/// One run of Copy into Book, which the user may end.
final class CopyTurn: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false, gathering: Task<BookCopies, Never>?
    var isCancelled: Bool { lock.withLock { cancelled } }
    /// Finds the originals and has the libraries make theirs. A turn that is cancelled returns soon, with what there is.
    func gather(_ body: @escaping @Sendable () async -> BookCopies) async -> BookCopies {
        let task = Task(operation: body)
        lock.withLock {
            gathering = task
            if cancelled { task.cancel() }
        }
        return await task.value
    }
    func cancel() {
        lock.withLock {
            cancelled = true
            gathering?.cancel()
        }
    }
}

/// Copy into Book… (`collectSources` of desktop/source-actions.ts): originals that are outside the book are copied into its folder, and the book then has the copies. It is no step of Undo, as in
/// the Electron app: the originals stay where they are, and Locate… can go back to one.
extension BookEditing {
    /// `keys`: as `photo:<id>`; nil for all. Returns what came of it, in words; nil when the user ended it, and then nothing has changed.
    func copyIntoBook(_ keys: [String]?) async throws -> String? {
        guard let pictures else { throw SourceFailure(errorDescription: Self.unsupported) }
        guard copying == nil else { throw SourceFailure(errorDescription: "ImageFlow is still copying other assets into the book.") }
        let turn = CopyTurn()
        copying = turn
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-copies-" + UUID().uuidString, isDirectory: true)
        defer {
            copying = nil
            isCopying = false
            onCopied?(nil)
            try? FileManager.default.removeItem(at: folder)
        }
        try await settleForSources()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let book = await session.current.snapshot
        let copies = await turn.gather { [weak self] in
            await pictures.copies(of: keys.map(Set.init), in: book, into: folder) { done, total in Task { @MainActor in if let self, self.copying === turn { self.onCopied?((done, total, .preparing)) } } }
        }
        guard !turn.isCancelled else { return nil }
        guard copies.missing.isEmpty else { throw SourceFailure(errorDescription: "Cannot include all assets. Locate or restore: " + copies.missing.joined(separator: ", ")) }
        let unproduced = copies.unproduced.isEmpty ? nil : copies.unproduced.count == 1 ? copies.unproduced[0] + " could not be copied: its source could not produce the original."
            : "\(copies.unproduced.count) photos could not be copied: their source could not produce the originals (" + copies.unproduced.joined(separator: ", ") + ")."
        guard !copies.items.isEmpty else {
            if let unproduced { throw SourceFailure(errorDescription: unproduced) }
            return "All assets are in the book already."
        }
        let files = copies.items.map { FileToCopy(original: $0.file.path, path: FileToCopy.path(in: $0.folder, of: $0.id, named: $0.name), isExact: true) }
        isCopying = true
        onCopied?((0, files.count, .copying))
        do { try await session.copyIn(files, copied: { [weak self] done in Task { @MainActor in self?.copied(done, of: files.count) } }, isWanted: { !turn.isCancelled }) } catch is CancellationError { return nil }
        do {
            guard !turn.isCancelled else { throw CancellationError() }
            let words = try await list(copies.items.map(\.key), of: book, .copied(zip(copies.items, files).map { ($0.kind.list, $0.id, $1.path, $0.provided) }))
            return [words, unproduced].compactMap { $0 }.joined(separator: " ")
        } catch {
            await session.takeOut(files)
            if error is CancellationError { return nil }
            throw error
        }
    }
    /// The edit, if the sources with these keys are still where `seen` has them: a copy of an original that was replaced meanwhile is not to take the new one's place.
    private func list(_ keys: [String], of seen: BookSnapshot, _ operation: EditOperation) async throws -> String {
        let before = OpenBookPictures.places(project: seen.project, photos: seen.photos)
        for _ in 0..<5 {
            let now = await session.current.snapshot, places = OpenBookPictures.places(project: now.project, photos: now.photos)
            guard keys.allSatisfy({ places[$0] == before[$0] }) else { throw SourceFailure(errorDescription: "Assets changed while they were copied. Please try again.") }
            switch await queue.request(EditRequest(basedOn: now.revision, edit: .operations([operation]), label: "Copy into book", ifStale: .refuse)) {
            case .applied(let applied): return applied.messages.joined(separator: " ")
            case .unchanged(_, _, let messages): return messages.joined(separator: " ")
            case .refused(let refusal) where refusal.code == EditRefusal.stale: continue
            case .refused(let refusal): throw SourceFailure(errorDescription: Self.words(refusal))
            }
        }
        throw SourceFailure(errorDescription: "The book kept changing while assets were copied. Please try again.")
    }

    // MARK: Originals found without the user

    /// Originals of linked texts and files that got another name in their folder, or were found in a folder that the user chose before. No step of Undo, and nothing that keeps the user from working.
    func follow(_ found: [FoundOriginal]) async -> Int {
        guard !found.isEmpty else { return 0 }
        let now = await session.current.snapshot, places = OpenBookPictures.places(project: now.project, photos: now.photos)
        // Located by the user since, or back after all: an app that saves may have moved it aside for a moment.
        let still = found.filter { original in original.from.map { places[original.key] == "linked " + $0 } ?? (places[original.key] != nil) && original.isGone }
        guard !still.isEmpty else { return 0 }
        do {
            try await relocate(still)
            return still.count
        } catch {
            fputs("Not located: \(error.localizedDescription)\n", stderr)
            return 0
        }
    }
    /// Looks in the folders that were chosen with Locate Folder… for originals that are missing. Says what it found, or nil.
    func lookInChosenFolders() async -> String? {
        guard let pictures else { return nil }
        let (found, tooLarge) = await pictures.originalsInChosenFolders()
        if !tooLarge.isEmpty { try? await session.approve([], forgetting: tooLarge) }
        let names = (try? await queue.sources().sources).map { sources in found.compactMap { sources.name($0.kind, $0.id) } } ?? []
        let count = await follow(found)
        guard count > 0 else { return nil }
        return (count == 1 && names.count == 1 ? names[0] + " was located" : count == 1 ? "1 asset was located" : "\(count) assets were located") + " in a folder you chose earlier for this book."
    }
}
