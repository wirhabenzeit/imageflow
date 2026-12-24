import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowPictures

/// Files for the book: imported from the panel or a drop, and found again where they were moved to. What the files are is looked at first (`FileImport`, `OpenBookPictures.originals`),
/// then the session copies or approves them, and one edit puts them on the book's lists.
extension BookEditing {
    /// Why nothing was done, for the user.
    struct SourceFailure: LocalizedError { let errorDescription: String? }

    /// Imports `paths`, which are files, folders and photos dragged out of Photos (`dragged`), as one step of Undo. `mode` is "copy" or "link". Returns what came of it, in words.
    ///
    /// Undo takes them off the book's lists; what was copied stays in the folder, for Redo, as the Electron app leaves it.
    func importFiles(_ paths: [String], mode: String, dragged: [DraggedPhoto]) async throws -> String { try await take(paths, mode: mode, dragged: dragged).words }
    /// The ID of the parameter file at `path` in the book, which gets it if it has not.
    func importFile(_ path: String, mode: String) async throws -> String {
        let (words, files) = try await take([path], mode: mode, dragged: [])
        if let new = files.first(where: { $0.kind == .file }) { return new.id }
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path, (sources, book) = try await queue.sources()
        guard let known = sources.files.first(where: { ($0.isLinked ? $0.path : book.url(of: $0.path).resolvingSymlinksInPath().path) == real }) else { throw SourceFailure(errorDescription: words) }
        return known.id
    }
    private func take(_ paths: [String], mode: String, dragged: [DraggedPhoto]) async throws -> (words: String, files: [FileImport.File]) {
        guard let pictures else { throw SourceFailure(errorDescription: Self.unsupported) }
        try await settle()
        let (photos, files) = try await PhotosDrop.split(paths, dragged, PhotosLibraries.shared)
        let (sources, book) = try await queue.sources()
        let found = await pictures.looking(at: files, links: mode == "link", isExplicit: mode != sources.importMode, accept: sources.fileTypes, in: book)
        // Links are approved before the book refers to them.
        try await session.approve(found.files.filter(\.isLinked).map { SourceGrant(key: $0.key, path: $0.path, accept: $0.kind == .file ? sources.fileTypes : nil) })
        let copies = found.files.filter { !$0.isLinked }.map { FileToCopy(original: $0.original, path: $0.path) }
        try await session.copyIn(copies)
        let added = found.files.map { file in
            ImportedFile(file.kind.list, id: file.id, path: file.path, isLinked: file.isLinked, title: file.kind == .photo ? file.title : nil, dialect: file.dialect)
        }
        do {
            return (try await say(.add(added, photos.map { .photos(cloud: $0.cloud, local: $0.local, name: $0.name) }, existing: found.existing, skipped: found.skipped, failed: found.failed), label: "Import assets"), found.files)
        } catch {
            await session.takeOut(copies)
            throw error
        }
    }

    /// The original of the source with this key, as `photo:<id>`, is the file at `path` now. This is no step of Undo.
    func locate(_ key: String, at path: String) async throws -> String {
        guard let pictures else { throw SourceFailure(errorDescription: Self.unsupported) }
        try await settle()
        let sources = try await queue.sources().sources
        let found = try await pictures.located(key, at: path, accept: sources.fileTypes)
        // Undo may have taken it away meanwhile: the edit says so.
        let name = sources.name(found.kind, found.id)
        try await relocate([found])
        return "Located " + (name ?? FoundOriginal.fileName(path)) + "."
    }

    /// Finds every missing original that is in the folder at `path`, which the book may look at from now on.
    func locate(in path: String) async throws -> String {
        guard let pictures else { throw SourceFailure(errorDescription: Self.unsupported) }
        try await settle()
        try await session.approve([], lookingIn: URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
        let (found, ambiguous) = await pictures.originals(in: path, of: try await queue.sources().book)
        if !found.isEmpty { try await relocate(found) }
        return (found.count == 1 ? "1 asset located." : "\(found.count) assets located.") + (ambiguous.isEmpty ? "" : " Multiple matches need Locate… for: " + ambiguous.joined(separator: ", "))
    }

    private func relocate(_ found: [FoundOriginal]) async throws {
        try await session.approve(found.map { SourceGrant(key: $0.key, path: $0.path, accept: $0.accept) })
        _ = try await say(.relocate(found.map { ($0.kind.list, $0.id, $0.path) }), label: "Locate source")
    }
    private func settle() async throws { if let problem = await settlePage?() { throw SourceFailure(errorDescription: problem) } }
    private func say(_ operation: EditOperation, label: String) async throws -> String {
        // It names all it is about, so it means the same in a book that has moved on.
        switch await queue.request(EditRequest(basedOn: BookRevision(id: ""), edit: .operations([operation]), label: label, ifStale: .apply)) {
        case .applied(let applied): return applied.messages.joined(separator: " ")
        case .unchanged(_, _, let messages): return messages.joined(separator: " ")
        case .refused(let refusal): throw SourceFailure(errorDescription: Self.words(refusal))
        }
    }
}

extension FileSource.Kind {
    fileprivate var list: SourceListKind { switch self { case .photo: return .photo; case .markdown: return .text; case .file: return .file } }
}
extension FoundOriginal { fileprivate static func fileName(_ path: String) -> String { (path as NSString).lastPathComponent } }
extension BookSources {
    fileprivate func name(_ kind: FileSource.Kind, _ id: String) -> String? {
        switch kind {
        case .photo: return photos.first { $0.id == id }?.fileName
        case .markdown: return texts.first { $0.id == id }?.fileName
        case .file: return files.first { $0.id == id }?.fileName
        }
    }
}
