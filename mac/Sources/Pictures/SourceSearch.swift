import Foundation

/// A file that was found or chosen for a source of the book, and that the book can read once it is approved.
public struct FoundOriginal: Equatable, Sendable {
    public let kind: FileSource.Kind, id: String
    /// Without links on the way.
    public let path: String
    /// Of a parameter file: the types to approve it with.
    public let accept: [String]?
    public var key: String { kind.rawValue + ":" + id }
}
public struct SourceProblem: LocalizedError, Equatable {
    public let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// Looks for the originals of a book in a folder that the user chose, and at a file chosen for one of them (`relinkFolder` and `relocateSource` of
/// desktop/source-actions.ts).
struct SourceSearch: Sendable {
    let folder: String
    let approvals: SourceApprovals
    let store: PicturePreviewStore
    static let maximumSize: Int64 = 50 << 20

    /// The file at `path` for a source, whatever the book has there now.
    func check(_ kind: FileSource.Kind, _ id: String, at path: String, accept: [String]?) throws -> FoundOriginal {
        guard let actual = URL(fileURLWithPath: path).realPath?.path else { throw SourceProblem("The file cannot be found.") }
        let found = FoundOriginal(kind: kind, id: id, path: actual, accept: kind == .file ? accept : nil)
        if kind == .file, accept?.contains(FileName.type(actual)) != true { throw SourceProblem("Choose a file with an extension accepted by the parameter.") }
        let file: FileSource.Found
        do { file = try FileSource(kind, id, path: actual, isLinked: true).find(in: folder, approvals.adding(found)).get() } catch { throw SourceProblem((error as? PictureProblem)?.text ?? error.localizedDescription) }
        if kind == .photo {
            do { _ = try PhotoFile.read(file.file, into: store) } catch { throw SourceProblem((error as? PictureProblem)?.text ?? error.localizedDescription) }
        } else if access(actual, R_OK) != 0 { throw SourceProblem("Access denied") }
        return found
    }

    /// `missing` in the folder at `place`. One whose own place is in it needs only to be approved. Any other is taken for its bytes, never for its name alone: `digests` are what each
    /// is known to have held. Also returned are those of which several files are the original.
    func look(for missing: [FileSource], in place: String, digests: [String: Set<String>]) -> (found: [FoundOriginal], ambiguous: [FileSource]) {
        guard let root = URL(fileURLWithPath: place).realPath?.path else { return ([], []) }
        let candidates = files(in: root, named: Set(missing.map { FileName.last($0.path) }))
        var found: [FoundOriginal] = [], ambiguous: [FileSource] = [], read: [String: String?] = [:]
        func digest(_ path: String) -> String? {
            if let known = read[path] { return known }
            let file = URL(fileURLWithPath: path)
            let digest = FileStamp(file).flatMap { $0.size <= Self.maximumSize ? try? Data(contentsOf: file) : nil }.map(PictureHash.sha256)
            read[path] = .some(digest)
            return digest
        }
        for source in missing {
            // A book that came from another Mac, or was copied, brings the file with its own type.
            let accept = source.kind == .file ? approvals.accept(source.key) ?? [source.fileExtension] : nil
            func take(_ path: String) { if let own = try? check(source.kind, source.id, at: path, accept: accept) { found.append(own) } }
            var info = stat()
            if source.isLinked, !approvals.allows(source), isIn(root, source.path), lstat(source.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, URL(fileURLWithPath: source.path).realPath?.path == source.path {
                take(source.path)
                continue
            }
            guard let known = digests[source.key], !known.isEmpty else { continue }
            let matches = candidates.filter { FileName.last($0) == FileName.last(source.path) && digest($0).map(known.contains) == true }
            if matches.count == 1 { take(matches[0]) } else if matches.count > 1 { ambiguous.append(source) }
        }
        return (found, ambiguous)
    }
    private func isIn(_ root: String, _ path: String) -> Bool { path.hasPrefix(root == "/" ? root : root + "/") }

    /// Without following links. A folder that cannot be read is passed over: nothing in it could be linked.
    private func files(in root: String, named names: Set<String>) -> [String] {
        var found: [String] = [], folders = [root]
        while let folder = folders.popLast() {
            guard let stream = opendir(folder) else { continue }
            defer { closedir(stream) }
            while let entry = readdir(stream) {
                let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self) }
                if name == "." || name == ".." { continue }
                let path = folder == "/" ? "/" + name : folder + "/" + name
                switch Int32(entry.pointee.d_type) {
                case DT_DIR: folders.append(path)
                case DT_REG: if names.contains(name) { found.append(path) }
                case DT_UNKNOWN:
                    // Some servers do not say.
                    var info = stat()
                    guard lstat(path, &info) == 0 else { continue }
                    if info.st_mode & S_IFMT == S_IFDIR { folders.append(path) } else if info.st_mode & S_IFMT == S_IFREG, names.contains(name) { found.append(path) }
                default: break
                }
            }
        }
        return found.sorted()
    }
}

extension OpenBookPictures {
    /// Looks at files the user chose for the book (`FileImport`). `project` and `photos` are the book as it is now. `kind`, `links` and `isExplicit` as there.
    public func looking(at paths: [String], as kind: FileSource.Kind? = nil, links: Bool, isExplicit: Bool, accept: [String], project: Data, photos: Data, folder: URL) async -> FileImport {
        await FileImport.looking(at: paths, as: kind, links: links, isExplicit: isExplicit, accept: accept, sources: FileSource.all(project: project, photos: photos), in: folder.path, store)
    }

    /// The file at `path` for the source with this key, or why it cannot be one. `accept` are the types of the template's file parameters.
    public func located(_ key: String, at path: String, accept: [String], place: PicturesPlace) async throws -> FoundOriginal {
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let kind = FileSource.Kind(rawValue: parts[0]) else { throw SourceProblem("This source is no longer registered.") }
        let search = SourceSearch(folder: place.folder.path, approvals: SourceApprovals(place.approvals), store: store)
        return try await Self.offMain { try search.check(kind, parts[1], at: path, accept: accept.isEmpty ? search.approvals.accept(key) : accept) }
    }

    /// Every original of the book that is not there and that is in the folder at `path`; and the names of those with several matches. `mirrored` are the digests of the
    /// book's copies of its linked texts and files.
    public func originals(in path: String, mirrored: [String: String], project: Data, photos: Data, place: PicturesPlace) async -> (found: [FoundOriginal], ambiguous: [String]) {
        let search = SourceSearch(folder: place.folder.path, approvals: SourceApprovals(place.approvals), store: store)
        let all = FileSource.all(project: project, photos: photos), reports = await reports(Set(all.filter { $0.kind == .photo }.map(\.id)))
        let digests = Dictionary(uniqueKeysWithValues: all.map { source in
            (source.key, Set([source.kind == .photo ? known(source.id) : mirrored[source.key]].compactMap { $0 }))
        })
        let answer = try? await Self.offMain {
            search.look(for: all.filter { source in
                if case .failure = source.find(in: search.folder, search.approvals) { return true }
                return source.kind == .photo && reports[source.id].map { ![.available, .pending].contains($0.state) } == true
            }, in: path, digests: digests)
        }
        return (answer?.found ?? [], (answer?.ambiguous ?? []).map { FileName.readable($0.path) })
    }

    private static func offMain<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try body() }) } }
    }
}
