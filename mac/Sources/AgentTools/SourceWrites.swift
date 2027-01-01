import Foundation
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowPictures

// MARK: import_sources

/// Files that the agent has put into the book's `inbox/`, copied to where the book keeps its sources and put on its lists, as one step of Undo. All of them or none.
extension ImportSourcesArguments: BookWrite {
    static var tool: AgentTool { .importSources }
    var footprint: EditFootprint { .book }
    var conversion: ConversionAnswer? { convert.map { $0 == .inPlace ? .convert : .keepCopy } }
    private static let maximumSize: Int64 = 100 << 20

    func prepare(_ book: BookSnapshot, _ place: WritePlace) async throws -> PreparedWrite<ImportSourcesResult> {
        let files = try originals(in: book.folder), wanted = FileSource.Kind(rawValue: kind.rawValue)!
        guard let found = await place.window.looking(at: files, as: wanted, accept: accept ?? [], in: book) else { throw AgentFailure.closed }
        // Electron leaves out what it cannot read, and then names the others by the wrong paths.
        let ids = files.compactMap { found.ids[$0] }
        guard ids.count == files.count else {
            let unread = zip(paths, files).filter { found.ids[$1] == nil }.map(\.0).joined(separator: ", ")
            throw AgentFailure("INVALID_IMPORT", "ImageFlow cannot read \(unread): damaged, too large, or not of the kind its name says. Nothing was imported.")
        }
        var answer = ImportSourcesResult.of(.ready, .bool(true))
        answer.sources = sources(ids)
        // All of them are in the book.
        if found.files.isEmpty { return .done(answer, isKept: true) }

        let session = place.session, copies = found.files.map { FileToCopy(original: $0.original, path: $0.path) }
        do { try await session.copyIn(copies) } catch { throw AgentFailure("AUTHORING_FAILED", "The files could not be copied into the book: " + error.localizedDescription) }
        guard let now = await place.book(after: book, with: copies.map(\.path)) else {
            await session.takeOut(copies)
            throw Overtaken()
        }
        let added = found.files.map { ImportedFile($0.kind.list, id: $0.id, path: $0.path, isLinked: false, title: $0.kind == .photo ? $0.title : nil) }
        return .edit(PreparedEdit(operations: [.addSources([], files: added, passedOver: PassedOver(existing: found.existing))], label: "Import assets", savedAs: "Import sources", book: now, sources: ids,
                                  answer: { [answer] _ in answer }, withdraw: { await session.takeOut(copies) }))
    }
    private func sources(_ ids: [String]) -> [ImportSourcesResult.Source] { zip(ids, paths).map { .init(id: $0, path: $1, kind: kind) } }

    /// Where the files are, each looked at only from outside.
    private func originals(in book: URL) throws -> [String] {
        let types = kind == .photo ? FileImport.photoTypes : kind == .markdown ? [".md"] : Set(accept ?? [])
        var files: [String] = [], size: Int64 = 0
        for path in paths {
            let file = book.appendingPathComponent(path)
            guard let actual = RealPath.of(file.path), let root = RealPath.of(book.path) else { throw AgentFailure("AUTHORING_FAILED", "There is no file \(path) in the book folder.") }
            guard actual.hasPrefix(root + "/inbox/") else { throw AgentFailure("PATH_NOT_ALLOWED", "The path points outside the book folder it must be in.") }
            if files.contains(actual) { throw AgentFailure("DUPLICATE_IMPORT", "Each import source must appear only once, including paths that resolve to the same file.") }
            var info = stat()
            guard stat(actual, &info) == 0, info.st_mode & S_IFMT == S_IFREG, types.contains(FileImport.type(of: actual)) else {
                throw AgentFailure("INVALID_IMPORT", "Every selected file must match the requested import kind.")
            }
            size += info.st_size
            if size > Self.maximumSize { throw AgentFailure("IMPORT_TOO_LARGE", "Import batches are limited to 100 MB.") }
            files.append(actual)
        }
        return files
    }

    func replay(_ save: SavedCheckpoints.Checkpoint, in book: BookSnapshot) -> ImportSourcesResult {
        var answer = ImportSourcesResult.of(.ready, .bool(true))
        answer.sources = sources(save.texts("sources"))
        return answer
    }
}
extension ImportSourcesResult: WriteAnswer {
    static func of(_ state: AgentState, _ committed: AgentCommitted) -> Self { Self(state: state, revision: nil, committed: committed) }
    mutating func tell(_ history: AgentHistory) { self.history = history }
}

// MARK: rename_source

/// Another name for the file of a text or parameter file that is in the book. Whatever uses it names its id, so only the book's list says where it is. No step of Undo.
extension RenameSourceArguments: BookWrite {
    static var tool: AgentTool { .renameSource }
    var footprint: EditFootprint { .book }
    var conversion: ConversionAnswer? { convert.map { $0 == .inPlace ? .convert : .keepCopy } }

    func prepare(_ book: BookSnapshot, _ place: WritePlace) async throws -> PreparedWrite<RenameSourceResult> {
        if (try? Value(parsing: book.photos))?.record?.has(source) == true { throw AgentFailure("INVALID_RENAME", "A photo is named by its title. Change it with set_photo_metadata.") }
        guard let file = FileSource.document(source, in: book.project) else {
            throw AgentFailure("SOURCE_NOT_FOUND", "The book has no source \(source). List them with inspect_book view sources.")
        }
        let rename: FileRename?
        do { rename = try FileRename(file, to: name, in: book.folder.path) } catch { throw AgentFailure("INVALID_RENAME", error.localizedDescription) }
        guard let rename else {
            var answer = RenameSourceResult.of(.ready, .bool(false))
            (answer.source, answer.notice) = (.init(file), "The source already has this name. Nothing was changed.")
            return .done(answer, isKept: false)
        }
        var answer = RenameSourceResult.of(.ready, .bool(true))
        answer.source = .init(file, at: rename.path)
        let operations = [EditOperation.relocateSources([RelocatedSource(file.kind.list, id: source, path: rename.path)])]
        func edit(_ book: BookSnapshot, withdraw: @escaping @Sendable () async -> Void = {}, settle: (@Sendable () async -> Void)? = nil) -> PreparedWrite<RenameSourceResult> {
            .edit(PreparedEdit(operations: operations, label: "Rename source", savedAs: nil, book: book, sources: [source], answer: { [answer] _ in answer }, withdraw: withdraw, settle: settle))
        }
        // The session saves a text with the book, so it has its new name when the book says so.
        if file.kind == .markdown { return edit(book) }

        // Any other file has both names until the book is saved.
        let session = place.session, copy: BookSession.SecondName?
        do { copy = try await session.duplicate(resource: rename.from, as: rename.path) } catch { throw AgentFailure("INVALID_RENAME", error.localizedDescription) }
        let withdraw = { @Sendable () async -> Void in
            if let copy { await session.drop(.new, of: copy) } else { _ = try? await session.duplicate(resource: rename.path, as: rename.from) }
        }
        guard let now = await place.book(after: book, with: [rename.from, rename.path]) else {
            await withdraw()
            throw Overtaken()
        }
        return edit(now, withdraw: withdraw) { if let copy { await session.drop(.old, of: copy) } }
    }

    func replay(_ save: SavedCheckpoints.Checkpoint, in book: BookSnapshot) -> RenameSourceResult {
        var answer = RenameSourceResult.of(.ready, .bool(true))
        answer.source = FileSource.document(source, in: book.project).map { .init($0) }
        return answer
    }
}
extension RenameSourceResult: WriteAnswer {
    static func of(_ state: AgentState, _ committed: AgentCommitted) -> Self { Self(state: state, revision: nil, committed: committed) }
    /// Electron says it, too, though the schema does not name it.
    mutating func tell(_ history: AgentHistory) { if let value = try? Value(encoding: history) { tell("history", value) } }
}
extension RenameSourceResult.Source {
    init(_ file: FileSource, at path: String? = nil) { self.init(id: file.id, kind: file.kind == .markdown ? .markdown : .file, path: path ?? file.path) }
}

extension FileSource.Kind {
    fileprivate var list: SourceListKind { switch self { case .photo: return .photo; case .markdown: return .text; case .file: return .file } }
}

enum RealPath {
    static func of(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }
}
