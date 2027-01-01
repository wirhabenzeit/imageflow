import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowLocations

/// Files of the book that no edit writes: pictures, files and the template. They have no Undo.
extension BookSession {
    /// Puts files into `template/`, `photos/` or `files/`, which are no edit and have no undo. The session looks at the folder only when `write` is done, so whoever
    /// follows the book hears of one change. `write` is given the book's folder; it should only rename what was prepared before, since a save waits for it.
    public func replaceResources(_ write: @escaping @Sendable (URL) throws -> Void) async throws { try await replaceResources(if: nil, write) }
    /// `isWanted` is asked when nothing else changes the folder or the book any more, until `write` is done.
    private func replaceResources(if isWanted: (() -> Bool)?, _ write: @escaping @Sendable (URL) throws -> Void) async throws {
        guard access == .edit else { throw BookError.notWritable(snapshot.folder.lastPathComponent) }
        await files.enter()
        defer { files.end() }
        guard !closed else { throw BookError.closed }
        if let pull { throw pull.problem }
        let folder = try await locate(), coordination = self.coordination
        do {
            if isWanted != nil { await edits.enter() }
            defer { if isWanted != nil { edits.end() } }
            if let isWanted { guard !closed, isWanted() else { return } }
            try await offMain { try coordination.write(folder) { url in try write(url) } }
        } catch {
            // It may have done a part.
            await look()
            throw error
        }
        await look()
    }

    /// Copies files into the book under new names, as `replaceResources` puts files there. The book does not list them yet: that is for the edit that follows, and
    /// `takeOut` is for the case that it is refused. Undo of that edit leaves the files where they are, for Redo.
    /// `copied` is told, on some thread, how many of them there are so far. `isWanted` is asked before each: when it says no, none is there and this throws `CancellationError`.
    public func copyIn(_ files: [FileToCopy], copied: @escaping @Sendable (Int) -> Void = { _ in }, isWanted: @escaping @Sendable () -> Bool = { true }) async throws {
        guard access == .edit, let state else { throw BookError.notWritable(snapshot.folder.lastPathComponent) }
        guard !files.isEmpty else { return }
        let folder = snapshot.folder.path, probe = BookImport.whileCopying
        let own = try await offMain { try BookImport.$whileCopying.carrying(probe) { try BookImport.staged(files, in: folder, state, copied: copied, isWanted: isWanted) } }
        do { try await replaceResources { try own.moveIn($0.path) } } catch {
            await offMain { own.takeBack(in: folder) }
            throw error
        }
        imports.append(own)
    }
    /// Takes away files that `copyIn` has just put there, which nothing lists.
    public func takeOut(_ files: [FileToCopy]) async {
        let listed = snapshot.documents.filter { BookPath.manifests.contains($0.key) }.values
        guard let own = imports.last(where: { $0.has(files) }), !own.isListed(in: Array(listed)) else { return }
        imports.removeAll { $0.has(files) }
        try? await replaceResources { own.takeBack(in: $0.path) }
    }

    /// Whether the copies that `copyIn` made of these files are what the originals hold now. False if that cannot be told.
    public func areCurrent(_ files: [FileToCopy]) async -> Bool {
        let folder = snapshot.folder.path
        return (try? await offMain {
            try files.allSatisfy { try BookFiles.read($0.original, maximum: .max) == BookFiles.read(folder + "/" + $0.path, maximum: .max) }
        }) ?? false
    }

    /// What keeps a file of the folder: the book as it is, on disk and when it was opened, what Undo and Redo can bring back, and copies that the book does not list yet.
    /// nil while it is not settled what the book is.
    private func filesInUse() -> (manifests: [Data], paths: Set<String>)? {
        guard !closed, pull == nil, outside == nil, writing == nil, interrupted == nil else { return nil }
        let steps = history.reachable, listed = [snapshot.documents, disk.documents, opened].flatMap { documents in BookPath.manifests.compactMap { documents[$0] } }
        // Revert to Last Opened looks for a source where it was last, which can be another place than when the book was opened.
        return (listed + steps.manifests, steps.paths.union(imports.flatMap(\.paths)).union(leaving).union(places.all.values))
    }
    /// The files that the book does not use any more, the largest first; none while that cannot be told.
    public func unusedFiles() async -> [UnusedFile] {
        guard access == .edit else { return [] }
        await files.enter()
        defer { files.end() }
        guard let used = filesInUse() else { return [] }
        let folder = snapshot.folder.path
        return (try? await offMain { try UnusedFile.find(in: folder, manifests: used.manifests, used: used.paths) }) ?? []
    }
    /// Gives those that are still unused, and as they were listed, to `trash`, which moves a file to the Trash. It is looked again while no edit is made and nothing is saved.
    /// No step of Undo: they are in the Trash.
    public func remove(unused listed: [UnusedFile], trash: @escaping @Sendable (URL) throws -> Void) async throws -> UnusedFile.Removed {
        guard access == .edit else { throw BookError.notWritable(snapshot.folder.lastPathComponent) }
        await files.enter()
        defer { files.end() }
        guard !closed else { throw BookError.closed }
        if let pull { throw pull.problem }
        let folder = try await locate().path
        await edits.enter()
        let removed: UnusedFile.Removed
        do {
            defer { edits.end() }
            guard let used = filesInUse() else { throw BookError.invalidChange("The book is being changed. Try again in a moment.") }
            removed = try await offMain { try UnusedFile.remove(listed, in: folder, manifests: used.manifests, used: used.paths, trash: trash) }
        }
        await look()
        return removed
    }

    /// A file in `files/` and the copy of it under another name, as both were when it was made.
    public struct SecondName: Sendable { let old: String, new: String, digest: String }

    /// Gives a file in `files/` a second name, where the book is to look for it from the next edit on. The file keeps the first one, too, so whichever of the two books is on disk
    /// finds it. `drop` takes the first away when the book is saved, or the second if the edit is not made. After a crash both may be there, as a copy may be that no list names.
    /// Names that are one to the volume, as they differ only in case, are exchanged at once, and the answer is nil.
    @discardableResult
    public func duplicate(resource path: String, as name: String) async throws -> SecondName? {
        guard BookPath.resourceFolders.contains(where: { path.hasPrefix($0 + "/") && name.hasPrefix($0 + "/") }) else { throw BookError.invalidChange("These files cannot be renamed.") }
        let folder = snapshot.folder.path, staged = folder + "/" + BookPath.staging()
        defer { BookFiles.remove(staged) }
        let copy = try await offMain { () -> SecondName? in
            let (file, other) = (try BookFiles.info(folder + "/" + path), try BookFiles.infoIfPresent(folder + "/" + name))
            guard BookFiles.isRegular(file) else { throw BookError.invalidChange("\(path) is no file.") }
            if let other {
                guard other.st_ino == file.st_ino, other.st_dev == file.st_dev else { throw BookFiles.failure("Renaming", name, EEXIST) }
                return nil
            }
            guard copyfile(folder + "/" + path, staged, nil, copyfile_flags_t(COPYFILE_CLONE)) == 0 else { throw BookFiles.failure("Copying", path) }
            try BookFiles.syncFile(staged)
            return SecondName(old: path, new: name, digest: try Self.digest(of: staged))
        }
        try await replaceResources { url in
            let target = url.path + "/" + name
            guard try copy == nil || BookFiles.infoIfPresent(target) == nil else { throw BookFiles.failure("Renaming", name, EEXIST) }
            let code = try BookFiles.move(copy == nil ? url.path + "/" + path : staged, target)
            guard code == 0 else { throw BookFiles.failure("Renaming", path, code) }
            try BookFiles.syncDirectory((target as NSString).deletingLastPathComponent)
        }
        return copy
    }
    private static func digest(of file: String) throws -> String { BookFiles.digest(try BookFiles.read(file, maximum: .max)) }

    public enum Name: Sendable { case old, new }
    /// Takes one of the two names away, unless this book or the one on disk lists it, or one that a volume may take for the same. A file is removed only while the other has the
    /// contents that were copied, too. If the other is gone, this one gets its name; so it does if another program has saved this one since and the other is still the copy. Else both stay.
    public func drop(_ name: Name, of file: SecondName) async {
        let (path, other) = name == .old ? (file.old, file.new) : (file.new, file.old), digest = file.digest
        defer { leaving.remove(path) }
        try? await replaceResources(if: { [self] in
            let listed = [snapshot.documents, disk.documents].flatMap { BookFormat.files($0[BookPath.project]) }
            guard !listed.map(BookPath.folded).contains(BookPath.folded(path)) else { return false }
            leaving.insert(path)
            return true
        }) { url in
            let (gone, kept) = (url.path + "/" + path, url.path + "/" + other)
            guard try BookFiles.infoIfPresent(kept) != nil else {
                _ = try BookFiles.move(gone, kept, UInt32(RENAME_EXCL))
                return
            }
            guard try Self.digest(of: kept) == digest else { return }
            if try Self.digest(of: gone) == digest { BookFiles.remove(gone) } else { _ = try BookFiles.move(gone, kept) }
        }
    }
}
