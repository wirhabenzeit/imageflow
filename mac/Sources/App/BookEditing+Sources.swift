import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowPhotosLibrary
import ImageFlowPictures

/// Files for the book: imported from the panel or a drop, and found again where they were moved to. What the files are is looked at first (`FileImport`, `OpenBookPictures.originals`),
/// then the session copies or approves them, and one edit puts them on the book's lists.
extension BookEditing {
    /// Why nothing was done, for the user.
    struct SourceFailure: LocalizedError { let errorDescription: String? }

    /// Imports `paths`, which are files, folders and photos dragged out of Photos (`dragged`), as one step of Undo. `mode` is "copy" or "link". Returns what came of it, in words.
    ///
    /// Undo takes them off the book's lists; what was copied stays in the folder, for Redo, as the Electron app leaves it.
    ///
    /// `place`: a box, or a photo set, of a sheet, which gets the first of them that fits; a set gets all photos. That is the same step of Undo.
    func importFiles(_ paths: [String], mode: String, dragged: [DraggedPhoto], onto place: DropPlace? = nil) async throws -> (words: String, sources: [String], isPlaced: Bool) {
        let (words, _, sources, isPlaced) = try await take(paths, mode: mode, dragged: dragged, onto: place)
        return (words, sources, isPlaced)
    }
    /// The ID of the parameter file at `path` in the book, which gets it if it has not.
    func importFile(_ path: String, mode: String) async throws -> String {
        let (words, files, _, _) = try await take([path], mode: mode, dragged: [])
        if let new = files.first(where: { $0.kind == .file }) { return new.id }
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path, (sources, book) = try await queue.sources()
        guard let known = sources.files.first(where: { ($0.isLinked ? $0.path : book.url(of: $0.path).resolvingSymlinksInPath().path) == real }) else { throw SourceFailure(errorDescription: words) }
        return known.id
    }
    private func take(_ paths: [String], mode: String, dragged: [DraggedPhoto], onto place: DropPlace? = nil) async throws -> (words: String, files: [FileImport.File], sources: [String], isPlaced: Bool) {
        guard let pictures else { throw SourceFailure(errorDescription: Self.unsupported) }
        try await settleForSources()
        let (photos, files) = try await PhotosDrop.split(paths, dragged, PhotosLibraries.shared)
        let (sources, book) = try await queue.sources()
        let found = await pictures.looking(at: files, links: mode == "link", isExplicit: mode != sources.importMode, accept: sources.fileTypes, in: book)
        // Links are approved before the book refers to them.
        try await session.approve(found.files.filter(\.isLinked).map { SourceGrant(key: $0.key, path: $0.path, accept: $0.kind == .file ? sources.fileTypes : nil) })
        let copies = found.files.filter { !$0.isLinked }.map { FileToCopy(original: $0.original, path: $0.path) }
        isCopying = true
        defer {
            isCopying = false
            onCopied?(nil)
        }
        try await session.copyIn(copies) { [weak self] done in Task { @MainActor in self?.copied(done, of: copies.count) } }
        let added = found.files.map { file in
            ImportedFile(file.kind.list, id: file.id, path: file.path, isLinked: file.isLinked, title: file.kind == .photo ? file.title : nil, dialect: file.dialect)
        }
        do {
            let live = try await queue.book().book, ids = photos.map { live.photo(cloud: $0.cloud)?.text ?? "ph-" + UUID().uuidString.lowercased().prefix(12) }
            let sources = ids.map { DroppedSource(ExactString($0), isPhoto: true) } + found.taken.filter { $0.kind != .file }.map { DroppedSource(ExactString($0.id), isPhoto: $0.kind == .photo) }
            let plan = place.flatMap { live.plan(placing: sources, in: $0) }
            let words = try await say([.add(added, photos.map { .photos(cloud: $0.cloud, local: $0.local, name: $0.name) }, ids: ids, existing: found.existing, skipped: found.skipped, failed: found.failed)]
                                      + (place.flatMap { at in plan.map { EditOperation.place($0, on: ExactString(at.spread), page: at.page(in: live)) } } ?? []), label: "Import assets")
            // The command that places them speaks of IDs.
            let said = [words.first ?? "", plan.map { $0.count == 1 ? "Placed in " + ($0.boxes.first?.label ?? "the book") + "." : "Placed \($0.count) of \(sources.count) assets." }].compactMap { $0 }
            return (said.joined(separator: " "), found.files, ids + found.taken.map(\.id), plan != nil)
        } catch {
            await session.takeOut(copies)
            throw error
        }
    }

    func copied(_ done: Int, of total: Int) { if isCopying { onCopied?((done, total, copying == nil ? .importing : .copying)) } }
    /// Has files that are imported from now on copied into the book, or left where they are.
    func set(copiesImports: Bool) async throws -> String { try await say(.importMode(copiesImports ? "copy" : "link"), label: "Import policy changed") }

    /// The original of the source with this key, as `photo:<id>`, is the file at `path` now. This is no step of Undo.
    func locate(_ key: String, at path: String) async throws -> String {
        guard let pictures else { throw SourceFailure(errorDescription: Self.unsupported) }
        try await settleForSources()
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
        try await settleForSources()
        try await session.approve([], lookingIn: URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
        let (found, ambiguous) = await pictures.originals(in: path, of: try await queue.sources().book)
        if !found.isEmpty { try await relocate(found) }
        return (found.count == 1 ? "1 asset located." : "\(found.count) assets located.") + (ambiguous.isEmpty ? "" : " Multiple matches need Locate… for: " + ambiguous.joined(separator: ", "))
    }

    /// Takes sources with these keys, all of one kind, out of the book.
    func remove(_ keys: [String]) async throws -> String {
        try await settleForSources()
        let named = keys.compactMap { Self.source($0) }
        guard let kind = named.first?.kind, named.allSatisfy({ $0.kind == kind }) else { throw SourceFailure(errorDescription: "Choose assets of one kind.") }
        return try await say(.removeSources(kind.list, named.map(\.id)), label: named.count == 1 ? "Remove asset" : "Remove \(named.count) assets")
    }
    /// Gives the text or file with this key, which is stored in the book, another name. No step of Undo.
    func rename(_ key: String, to name: String) async throws -> String {
        try await settleForSources()
        guard let (kind, id) = Self.source(key) else { throw SourceFailure(errorDescription: "Unknown asset.") }
        let book = await session.current.snapshot
        guard let file = FileSource.document(id, in: book.project), file.kind == kind else { throw SourceFailure(errorDescription: "The book has no such asset any more.") }
        guard let rename = try FileRename(file, to: name, in: book.folder.path) else { return "The asset has this name already." }
        let operation = EditOperation.relocate([(kind.list, id, rename.path)]), said = "Renamed to " + name + "."
        // The session saves a text with the book, so it has its new name when the book says so.
        guard kind == .file else {
            _ = try await say(operation, label: "Rename source")
            return said
        }
        // Any other file has both names until the book is saved.
        let copy = try await session.duplicate(resource: rename.from, as: rename.path)
        do { _ = try await say(operation, label: "Rename source") } catch {
            if let copy { await session.drop(.new, of: copy) } else { _ = try? await session.duplicate(resource: rename.path, as: rename.from) }
            throw error
        }
        if let copy, (try? await queue.saveNow(within: 10)) != nil { await session.drop(.old, of: copy) }
        return said
    }
    /// Adds an empty text and says which it is.
    func newText(_ file: String) async throws -> (words: String, id: String) {
        let name = file.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\.md$", with: "", options: [.regularExpression, .caseInsensitive])
        guard (1...100).contains(name.count), name != ".", name != "..", !name.unicodeScalars.contains(where: { "/\\".unicodeScalars.contains($0) || $0.value < 32 }) else {
            throw SourceFailure(errorDescription: "Choose a text name of 1–100 characters without slashes.")
        }
        try await settleForSources()
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-text-" + UUID().uuidString + ".md")
        try Data().write(to: empty)
        defer { try? FileManager.default.removeItem(at: empty) }
        let id = "tx-" + UUID().uuidString.lowercased().prefix(12), path = "texts/" + id + "-" + name + ".md", copies = [FileToCopy(original: empty.path, path: path)]
        try await session.copyIn(copies)
        do { _ = try await say(.add([ImportedFile(.text, id: id, path: path, isLinked: false)]), label: "New text") } catch {
            await session.takeOut(copies)
            throw error
        }
        return ("Added " + name + ".", String(id))
    }
    /// Selects photos of the book in Lightroom Classic.
    func showInLightroom(_ ids: [String]) async throws -> String? {
        guard let libraries = pictures?.libraries else { throw SourceFailure(errorDescription: Self.unsupported) }
        struct Photo: Decodable { struct Place: Decodable { let catalog: String, uuid: String }; let lightroom: Place? }
        let photos = (try? JSONDecoder().decode([String: Photo].self, from: await session.current.snapshot.photos)) ?? [:]
        return try await libraries.showInLightroom(ids.compactMap { photos[$0]?.lightroom.map { ($0.catalog, $0.uuid) } })
    }

    /// The address at which Photos shows these photos, or the first of them, and what to tell the user.
    func photosAddress(of ids: [String]) async throws -> (url: URL, words: String?) {
        guard let libraries = pictures?.libraries else { throw SourceFailure(errorDescription: Self.unsupported) }
        struct Photo: Decodable { struct Place: Decodable { let cloud: String, local: String? }; let photos: Place? }
        let photos = (try? JSONDecoder().decode([String: Photo].self, from: await session.current.snapshot.photos)) ?? [:]
        return try await libraries.showInPhotos(ids.compactMap { photos[$0]?.photos.map { ($0.cloud, $0.local) } })
    }

    func relocate(_ found: [FoundOriginal]) async throws {
        try await session.approve(found.map { SourceGrant(key: $0.key, path: $0.path, accept: $0.accept) })
        _ = try await say(.relocate(found.map { ($0.kind.list, $0.id, $0.path) }), label: "Locate source")
    }
    /// Reads `photo:<id>`, `markdown:<id>` or `file:<id>`.
    static func source(_ key: String) -> (kind: FileSource.Kind, id: String)? {
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let kind = FileSource.Kind(rawValue: parts[0]) else { return nil }
        return (kind, parts[1])
    }
    func settleForSources() async throws { if let problem = await settlePage?() { throw SourceFailure(errorDescription: problem) } }
    func say(_ operation: EditOperation, label: String) async throws -> String { try await say([operation], label: label).joined(separator: " ") }
    private func say(_ operations: [EditOperation], label: String) async throws -> [String] {
        // It names all it is about, so it means the same in a book that has moved on.
        switch await queue.request(EditRequest(basedOn: BookRevision(id: ""), edit: .operations(operations), label: label, ifStale: .apply)) {
        case .applied(let applied): return applied.messages
        case .unchanged(_, _, let messages): return messages
        case .refused(let refusal): throw SourceFailure(errorDescription: Self.words(refusal))
        }
    }
}

extension FileSource.Kind {
    var list: SourceListKind { switch self { case .photo: return .photo; case .markdown: return .text; case .file: return .file } }
}
extension FoundOriginal { fileprivate static func fileName(_ path: String) -> String { (path as NSString).lastPathComponent } }
extension BookSources {
    func name(_ kind: FileSource.Kind, _ id: String) -> String? {
        switch kind {
        case .photo: return photos.first { $0.id == id }?.fileName
        case .markdown: return texts.first { $0.id == id }?.fileName
        case .file: return files.first { $0.id == id }?.fileName
        }
    }
}
