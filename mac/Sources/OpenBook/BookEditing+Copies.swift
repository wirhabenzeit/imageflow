import Foundation
import ImageFlowBook
import ImageFlowEditing
import ImageFlowPictures
import Synchronization

/// One run of Copy into Book, which the user may end.
public final class CopyTurn: Sendable {
    private struct State {
        var cancelled = false, gathering: Task<BookCopies, Never>?
    }
    private let state = Mutex(State())
    public var isCancelled: Bool { state.withLock { $0.cancelled } }
    /// Finds the originals and has the libraries make theirs. A turn that is cancelled returns soon, with what there is.
    func gather(_ body: @escaping @Sendable () async -> BookCopies) async -> BookCopies {
        let task = Task(operation: body)
        state.withLock { state in
            state.gathering = task
            if state.cancelled { task.cancel() }
        }
        return await task.value
    }
    public func cancel() {
        state.withLock { state in
            state.cancelled = true
            state.gathering?.cancel()
        }
    }
}

/// Copy into Book… (`collectSources` of desktop/source-actions.ts): originals that are outside the book are copied into its folder, and the book then has the copies. It is no step of Undo, as in
/// the Electron app: the originals stay where they are, and Locate… can go back to one.
extension BookEditing {
    /// Which of these originals cannot be read now, so that no copy of them is offered.
    public func unreachable(of keys: [String]) async -> [UnreachableOriginal] {
        guard let pictures else { return [] }
        return await pictures.unreachable(of: Set(keys), in: await session.current.snapshot)
    }
    /// `keys`: as `photo:<id>`; nil for all. Returns what came of it, in words; nil when the user ended it, and then nothing has changed.
    public func copyIntoBook(_ keys: [String]?) async throws -> String? {
        guard let pictures else { throw SourceFailure(errorDescription: Self.unsupported) }
        guard copying == nil else { throw SourceFailure(errorDescription: "ImageFlow is still copying other assets into the book.") }
        let turn = CopyTurn()
        copying = turn
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-copies-" + UUID().uuidString, isDirectory: true)
        defer {
            copying = nil
            isCopying = false
            tellCopied(nil)
            try? FileManager.default.removeItem(at: folder)
        }
        try await settleForSources()
        // A text that cannot be saved is better known before a long copying than after it.
        try await settleTexts(keys.map(Self.texts), holds: false)
        try await readyToEdit()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let book = await session.current.snapshot
        let copies = await turn.gather { [weak self] in
            await pictures.copies(of: keys.map(Set.init), in: book, into: folder) { [weak self] done, total in Task { @MainActor [weak self] in if let self, self.copying === turn { self.tellCopied((done, total, .preparing)) } } }
        }
        guard !turn.isCancelled else { return nil }
        // The window asks before it copies (`unreachable`): these went away since.
        if let first = copies.missing.first {
            throw SourceFailure(errorDescription: copies.missing.count == 1 ? "The original of “\(first.name)” cannot be read right now. Nothing was copied."
                : "\(copies.missing.count.formatted()) originals cannot be read right now, “\(first.name)” among them. Nothing was copied.")
        }
        let unproduced = copies.unproduced.isEmpty ? nil : copies.unproduced.count == 1 ? copies.unproduced[0] + " could not be copied: its source could not produce the original."
            : "\(copies.unproduced.count) photos could not be copied: their source could not produce the originals (" + copies.unproduced.joined(separator: ", ") + ")."
        guard !copies.items.isEmpty else {
            if let unproduced { throw SourceFailure(errorDescription: unproduced) }
            return "All assets are in the book already."
        }
        let files = copies.items.map { FileToCopy(original: $0.file.path, path: FileToCopy.path(in: $0.folder, of: $0.id, named: $0.name), isExact: true) }
        // Photos can take minutes, in which a text is still written, here or by another program. So the texts and files come last.
        let photos = zip(copies.items, files).filter { $0.0.kind == .photo }.map(\.1), others = zip(copies.items, files).filter { $0.0.kind != .photo }.map(\.1)
        func copy(_ some: [FileToCopy], after count: Int) async throws {
            try await session.copyIn(some, copied: { [weak self] done in Task { @MainActor in self?.copied(count + done, of: files.count) } }, isWanted: { !turn.isCancelled })
            guard !turn.isCancelled else { throw CancellationError() }
        }
        isCopying = true
        tellCopied((0, files.count, .copying))
        defer { releaseTexts() }
        do {
            try await copy(photos, after: 0)
            // Nothing is typed into these texts from here until the book has the copies.
            try await settleTexts(Self.texts(copies.items.map(\.key)), holds: true)
            try await copy(others, after: photos.count)
            let words = try await list(copies.items.map(\.key), of: book, .relocateSources(zip(copies.items, files).map { RelocatedSource($0.kind.list, id: $0.id, path: $1.path, provided: $0.provided) }, areCopies: true)) { [session] in
                if await session.areCurrent(others) { return true }
                await session.takeOut(others)
                try await copy(others, after: photos.count)
                return false
            }
            return [words, Self.ownCopies(copies.items.filter(\.isOwnCopy).map(\.name)), unproduced].compactMap { $0 }.joined(separator: " ")
        } catch {
            for some in [photos, others] { await session.takeOut(some) }
            if error is CancellationError { return nil }
            throw error
        }
    }
    private static func texts(_ keys: [String]) -> Set<String> { Set(keys.compactMap { source($0) }.filter { $0.kind == .markdown }.map(\.id)) }
    /// What was not copied from its original.
    private static func ownCopies(_ names: [String]) -> String? {
        guard let first = names.first else { return nil }
        if names.count == 1 { return "The original of “\(first)” is not on this Mac: the book’s own copy of it was used." }
        return "The originals of " + names.map { "“\($0)”" }.joined(separator: ", ") + " are not on this Mac: the book’s own copies of them were used."
    }
    /// The edit, if the sources with these keys are still where `seen` has them: a copy of an original that was replaced meanwhile is not to take the new one's place.
    /// `areCurrent`: asked just before the edit, whether the copies are what the originals are now; if not, it has made them anew.
    private func list(_ keys: [String], of seen: BookSnapshot, _ operation: EditOperation, areCurrent: () async throws -> Bool) async throws -> String {
        let known = await session.sourceLocations, before = OpenBookPictures.places(project: seen.project, photos: seen.photos, known)
        for _ in 0..<5 {
            let now = await session.current.snapshot, places = await OpenBookPictures.places(project: now.project, photos: now.photos, session.sourceLocations)
            guard keys.allSatisfy({ places[$0] == before[$0] }) else { throw SourceFailure(errorDescription: "Assets changed while they were copied. Please try again.") }
            guard try await areCurrent() else { continue }
            switch await queue.request(EditRequest(basedOn: now.revision, edit: .operations([operation]), label: "Copy into book", ifStale: .refuse)) {
            case .applied(let applied): return applied.messages.joined(separator: " ")
            case .unchanged(_, _, let messages): return messages.joined(separator: " ")
            case .refused(let refusal) where refusal.code == EditRefusal.stale: continue
            case .refused(let refusal): throw SourceFailure(errorDescription: Self.words(refusal))
            }
        }
        throw SourceFailure(errorDescription: "The book or its texts kept changing while assets were copied. Please try again.")
    }

    // MARK: Originals found without the user

    /// Originals of linked texts and files that got another name in their folder, or were found in a folder that the user chose before. No step of Undo, and nothing that keeps the user from working.
    @discardableResult
    public func follow(_ found: [FoundOriginal]) async -> Int {
        guard !found.isEmpty else { return 0 }
        let now = await session.current.snapshot, places = await OpenBookPictures.places(project: now.project, photos: now.photos, session.sourceLocations)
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
    public func lookInChosenFolders() async -> String? {
        guard let pictures else { return nil }
        let (found, tooLarge) = await pictures.originalsInChosenFolders()
        if !tooLarge.isEmpty { try? await session.approve([], forgetting: tooLarge) }
        let names = (try? await queue.sources().sources).map { sources in found.compactMap { sources.name($0.kind, $0.id) } } ?? []
        let count = await follow(found)
        guard count > 0 else { return nil }
        return (count == 1 && names.count == 1 ? names[0] + " was located" : count == 1 ? "1 asset was located" : "\(count) assets were located") + " in a folder you chose earlier for this book."
    }
}
