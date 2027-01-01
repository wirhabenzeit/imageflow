import Foundation
import ImageFlowLocations
import Synchronization

/// A file that was found or chosen for a source of the book, and that the book can read once it is approved.
public struct FoundOriginal: Equatable, Sendable {
    public let kind: FileSource.Kind, id: String
    /// Without links on the way.
    public let path: String
    /// Of a parameter file: the types to approve it with.
    public let accept: [String]?
    public var key: String { kind.rawValue + ":" + id }
    /// Where the book has it, of one that was found without the user.
    public internal(set) var from: String?
    init(kind: FileSource.Kind, id: String, path: String, accept: [String]?, from: String? = nil) { (self.kind, self.id, self.path, self.accept, self.from) = (kind, id, path, accept, from) }
    /// Whether the original is still gone from where the book has it: an app that saves may have moved it aside for a moment. One that is where it was is only to be approved anew, as its bookmark
    /// leads there no longer or would not follow it.
    public var isGone: Bool { from == path || from.map { URL(fileURLWithPath: $0).realPath?.path != $0 } ?? true }
}
public struct SourceProblem: LocalizedError, Equatable {
    public let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// Looks for the originals of a book in a folder that the user chose, and at a file chosen for one of them (`relinkFolder` and `relocateSource` of
/// desktop/source-actions.ts).
struct SourceSearch: Sendable {
    let folder: String
    let locations: SourceLocations
    let store: PicturePreviewStore
    static let maximumSize: Int64 = 50 << 20

    /// The file at `path` for a source, whatever the book has there now.
    func check(_ kind: FileSource.Kind, _ id: String, at path: String, accept: [String]?) throws -> FoundOriginal {
        guard let actual = URL(fileURLWithPath: path).realPath?.path else { throw SourceProblem("The file cannot be found.") }
        let found = FoundOriginal(kind: kind, id: id, path: actual, accept: kind == .file ? accept : nil)
        if kind == .file, accept?.contains(FileName.type(actual)) != true { throw SourceProblem("Choose a file with an extension accepted by the parameter.") }
        let file: FileSource.Found
        var chosen = SourceLocations()
        chosen.grant(URL(fileURLWithPath: actual), to: found.key, accept: accept)
        do { file = try FileSource(kind, id, path: actual, isLinked: true).find(in: folder, chosen).get() } catch { throw SourceProblem(error.text) }
        if kind == .photo {
            do { _ = try PhotoFile.read(file.file, into: store) } catch { throw SourceProblem((error as? PictureProblem)?.text ?? error.localizedDescription) }
        } else if access(actual, R_OK) != 0 { throw SourceProblem("Access denied") }
        return found
    }

    /// `missing` in the folder at `place`. One whose own place is in it needs only to be approved. Any other is taken for its bytes, never for its name alone: `digests` are what each
    /// is known to have held. Also returned are those of which several files are the original.
    func look(for missing: [FileSource], in place: String, digests: [String: Set<String>]) -> (found: [FoundOriginal], ambiguous: [FileSource]) {
        guard let root = URL(fileURLWithPath: place).realPath?.path else { return ([], []) }
        return look(for: missing, among: files(in: root, named: Set(missing.map(\.name))) ?? [], digests: digests) { source in
            var info = stat()
            // Where a converted book had it counts only while the book calls it so: it may be linked to another file since, on another Mac.
            return source.isLinked && locations.allowed(source.key, at: source.written) == nil && (source.written != nil || SourceLocations.isName(source.name, of: source.path)) && isIn(root, source.path) && lstat(source.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && URL(fileURLWithPath: source.path).realPath?.path == source.path
        }
    }
    /// `missing` in the folders that the user chose earlier, without being asked: only by the bytes, never as the file that the book names, so that no book has this Mac read a file by naming it. With
    /// them, the folders that have too much in them to be searched so. Nothing is found while there is one: whether a match is the only one cannot be told.
    func look(for missing: [FileSource], inChosen places: [String], digests: [String: Set<String>], limit: Int = largestChosenFolder) -> (found: [FoundOriginal], tooLarge: [String]) {
        let names = Set(missing.map(\.name))
        var candidates: Set<String> = [], tooLarge: [String] = []
        for place in places { if let files = files(in: place, named: names, limit: limit) { candidates.formUnion(files) } else { tooLarge.append(place) } }
        guard tooLarge.isEmpty else { return ([], tooLarge) }
        let paths = Dictionary(missing.map { ($0.key, $0.path) }, uniquingKeysWith: { first, _ in first })
        return (look(for: missing, among: candidates.sorted(), digests: digests) { _ in false }.found.map { found in
            var own = found
            own.from = paths[found.key]
            return own
        }, [])
    }
    /// Those of `missing` whose bookmark leads nowhere, as after a Mac was restored, but whose file is at the last known path: known by its bytes, for another one can have that place.
    func stillThere(_ missing: [FileSource], digests: [String: Set<String>]) -> [FoundOriginal] {
        missing.compactMap { source in
            let file = URL(fileURLWithPath: source.path)
            guard let entry = locations.entries[source.key], let known = digests[source.key], file.path.hasPrefix("/"), let size = FileStamp(file)?.size, size <= Self.maximumSize,
                  let contents = try? Data(contentsOf: file), known.contains(PictureHash.sha256(contents)),
                  var found = try? check(source.kind, source.id, at: source.path, accept: entry.accept) else { return nil }
            found.from = source.path
            return found
        }
    }
    /// The most entries in a folder that is searched without the user: a whole vault, not a whole disk (`chosenFolderEntries` of desktop/source-actions.ts).
    static let largestChosenFolder = 200_000

    private func look(for missing: [FileSource], among candidates: [String], digests: [String: Set<String>], isInPlace: (FileSource) -> Bool) -> (found: [FoundOriginal], ambiguous: [FileSource]) {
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
            let accept = source.kind == .file ? locations.accept(source.key) ?? [source.fileExtension] : nil
            func take(_ path: String) { if let own = try? check(source.kind, source.id, at: path, accept: accept) { found.append(own) } }
            if isInPlace(source) {
                take(source.path)
                continue
            }
            guard let known = digests[source.key], !known.isEmpty else { continue }
            let matches = candidates.filter { FileName.last($0) == source.name && digest($0).map(known.contains) == true }
            if matches.count == 1 { take(matches[0]) } else if matches.count > 1 { ambiguous.append(source) }
        }
        return (found, ambiguous)
    }
    private func isIn(_ root: String, _ path: String) -> Bool { path.hasPrefix(root == "/" ? root : root + "/") }

    /// Without following links. A folder that cannot be read is passed over: nothing in it could be linked. nil if there are more than `limit` files and folders.
    private func files(in root: String, named names: Set<String>, limit: Int = .max) -> [String]? {
        var found: [String] = [], folders = [root], seen = 0
        while let folder = folders.popLast() {
            guard let stream = opendir(folder) else { continue }
            defer { closedir(stream) }
            while let entry = readdir(stream) {
                let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self) }
                if name == "." || name == ".." { continue }
                seen += 1
                if seen > limit { return nil }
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
    public func looking(at paths: [String], as kind: FileSource.Kind? = nil, links: Bool, isExplicit: Bool, accept: [String], project: Data, photos: Data, place: PicturesPlace) async -> FileImport {
        await FileImport.looking(at: paths, as: kind, links: links, isExplicit: isExplicit, accept: accept, sources: FileSource.all(project: project, photos: photos, place.locations), in: place.folder.path, store)
    }

    /// The file at `path` for the source with this key, or why it cannot be one. `accept` are the types of the template's file parameters.
    public func located(_ key: String, at path: String, accept: [String], place: PicturesPlace) async throws -> FoundOriginal {
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let kind = FileSource.Kind(rawValue: parts[0]) else { throw SourceProblem("This source is no longer registered.") }
        let search = SourceSearch(folder: place.folder.path, locations: place.locations, store: store)
        return try await Self.offMain { try search.check(kind, parts[1], at: path, accept: accept.isEmpty ? search.locations.accept(key) : accept) }
    }

    /// Every original of the book that is not there and that is in the folder at `path`; and the names of those with several matches. `mirrored` are the digests of the
    /// book's copies of its linked texts and files.
    public func originals(in path: String, mirrored: [String: String], project: Data, photos: Data, place: PicturesPlace) async -> (found: [FoundOriginal], ambiguous: [String]) {
        let search = SourceSearch(folder: place.folder.path, locations: place.locations, store: store)
        let all = FileSource.all(project: project, photos: photos, place.locations), reports = await reports(Set(all.filter { $0.kind == .photo }.map(\.id)))
        let digests = Dictionary(uniqueKeysWithValues: all.map { source in
            (source.key, Set([source.kind == .photo ? known(source.id) : mirrored[source.key]].compactMap { $0 }))
        })
        let answer = try? await Self.offMain {
            search.look(for: all.filter { source in
                if case .failure = source.find(in: search.folder, search.locations) { return true }
                return source.kind == .photo && reports[source.id].map { ![.available, .pending].contains($0.state) } == true
            }, in: path, digests: digests)
        }
        return (answer?.found ?? [], (answer?.ambiguous ?? []).map { FileName.readable($0.name) })
    }

    /// Linked originals of the book that are missing here or were never allowed, in the folders that the user chose for it with Locate Folder…; and those of the folders that are too large and should be
    /// forgotten. One on a disk that is not connected is away and not missing: a backup of it is not to take its place. Each source is looked for once, and all again when a folder is there that was not: so a book of which something is away costs one search (`locateInChosenFolders` of
    /// desktop/source-actions.ts).
    public func originalsInChosenFolders(mirrored: @escaping @Sendable () -> [String: String], project: Data, photos: Data, place: PicturesPlace) async -> (found: [FoundOriginal], tooLarge: [String]) {
        let search = SourceSearch(folder: place.folder.path, locations: place.locations, store: store)
        let linked = FileSource.all(project: project, photos: photos, place.locations).filter(\.isLinked)
        guard !linked.isEmpty else { return ([], []) }
        let known = Dictionary(linked.filter { $0.kind == .photo }.compactMap { source in self.known(source.id).map { (source.key, Set([$0])) } }, uniquingKeysWith: { first, _ in first }), chosen = chosen
        let answer = try? await Self.offMain { () -> (found: [FoundOriginal], tooLarge: [String]) in
            let missing = linked.filter { source in
                if case .failure(let problem) = source.find(in: search.folder, search.locations) { return [.missing, .unapproved].contains(problem.state) && !source.isOnAbsentVolume() }
                return false
            }
            let open = search.locations.folders.compactMap { place in place.data == nil ? (place.path, nil) : place.open().map { ($0.url.path, $0) } }.filter { (path: String, _: FileAccess?) in
                var info = stat()
                return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            }
            guard !missing.isEmpty, chosen.begin(Set(missing.map(\.key)), in: open.map(\.0)) else { return ([], []) }
            let digests = known.merging(mirrored().mapValues { Set([$0]) }) { $0.union($1) }
            let back = search.stillThere(missing, digests: digests), others = missing.filter { source in !back.contains { $0.key == source.key } }
            guard !open.isEmpty, !others.isEmpty else { return (back, []) }
            var answer = withExtendedLifetime(open) { search.look(for: others, inChosen: open.map(\.0), digests: digests) }
            answer.found += back
            // The next search is in the folders that are left.
            if !answer.tooLarge.isEmpty { chosen.forget() }
            return answer
        }
        return answer ?? ([], [])
    }

    private static func offMain<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try body() }) } }
    }
}

/// What was looked for in the folders that were chosen for a book, since it was opened.
final class ChosenFolders: Sendable {
    private struct State {
        var looked: Set<String> = [], present: [String] = []
    }
    private let state = Mutex(State())
    /// Whether there is something new to look for: one of these sources, or a folder.
    func begin(_ missing: Set<String>, in folders: [String]) -> Bool {
        state.withLock { state in
            defer { (state.looked, state.present) = (missing, folders) }
            return !missing.isEmpty && (folders != state.present || !missing.isSubset(of: state.looked))
        }
    }
    func forget() { state.withLock { ($0.looked, $0.present) = ([], []) } }
}
