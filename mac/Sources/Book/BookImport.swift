import Foundation

/// A file from elsewhere that is to be copied into the book, at a new path in `photos/`, `texts/` or `files/`.
public struct FileToCopy: Equatable, Sendable {
    public let original: String, path: String
    /// The copy takes the place of the original, so it has to be all of it: one that is written to meanwhile is copied anew, and refused if that does not end.
    public let isExact: Bool
    public init(original: String, path: String, isExact: Bool = false) { (self.original, self.path, self.isExact) = (original, path, isExact) }

    /// Where a copy of an original goes that the book has linked until now (`managedCopy` of desktop/source-actions.ts): a folder of its own, as the ID in its name is listed already.
    public static func path(in folder: String, of id: String, named name: String) -> String { folder + "/" + id + "-" + UUID().uuidString.lowercased().prefix(8) + "/" + name }
}

/// Copies on their way into a book. They are made beside it, whole and flushed, and then only renamed, so a save need not wait for them. Until the book on
/// disk lists them, a record in the book's state says which they are: the next opening after a crash takes away those that no list names (Imports in
/// desktop/persistence.ts, whose names these are).
struct BookImport: Sendable {
    /// In the book's folder.
    private let staging: String
    private let paths: [String]
    private let record: String

    private static let stagingName = "import-", stem = #"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}"#
    private static func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: "^" + pattern + "$", options: .regularExpression) != nil }
    /// The name of a copy holds the id of its source, which is how it is known whether the book lists it. That of a source which the book had before is in a folder with a random name.
    private static func id(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count == 3 {
            guard matches(path, #"(photos|texts|files)/[A-Za-z0-9_-]{1,256}-[0-9a-f]{8}/[^/\x00]+"#), parts[2] != ".", parts[2] != ".." else { return nil }
            return String(parts[1].suffix(9)) + "/"
        }
        guard matches(path, #"(photos|texts|files)/(ph|tx|fl)-[0-9a-f-]{12}-[^/\x00]+"#), let name = parts.last else { return nil }
        return String(name.prefix(15))
    }

    /// Makes the copies. Throws after having taken away what it made.
    static func staged(_ files: [FileToCopy], in folder: String, _ state: StateFolder, copied: (Int) -> Void = { _ in }, isWanted: () -> Bool = { true }) throws -> BookImport {
        guard files.allSatisfy({ id($0.path) != nil }) else { throw BookError.invalidChange("These files cannot be copied into the book.") }
        let name = BookFiles.newName(), own = BookImport(staging: BookPath.stagingPrefix + stagingName + name + ".tmp", paths: files.map(\.path), record: state.path + "/" + stagingName + name + ".json")
        do {
            let text = try JSONSerialization.data(withJSONObject: ["version": 1, "staging": own.staging, "targets": own.paths] as [String: Any], options: .sortedKeys)
            try BookFiles.replace(own.record, with: text)
            try BookFiles.syncDirectory(state.path)
            try BookFiles.makeNewFolder(folder + "/" + own.staging, mode: 0o755)
            for (count, file) in files.enumerated() {
                guard isWanted() else { throw CancellationError() }
                let copy = folder + "/" + own.place(of: file.path)
                try Self.copy(file, to: copy)
                guard chmod(copy, 0o644) == 0 else { throw BookFiles.failure("Copying", copy) }
                // The date stands in for the one of a photo that does not say when it was taken.
                var info = stat()
                if stat(file.original, &info) == 0 { _ = utimensat(AT_FDCWD, copy, [info.st_atimespec, info.st_mtimespec], 0) }
                try BookFiles.syncFile(copy)
                copied(count + 1)
            }
        } catch {
            own.takeBack(in: folder)
            throw error
        }
        return own
    }
    private static func copy(_ file: FileToCopy, to copy: String) throws {
        /// Tells one state of a file from another.
        func state() throws -> [Int64] {
            var info = stat()
            guard stat(file.original, &info) == 0 else { throw BookFiles.failure("Copying", file.original) }
            return [Int64(info.st_dev), Int64(bitPattern: UInt64(info.st_ino)), Int64(info.st_size), Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec), Int64(info.st_ctimespec.tv_sec), Int64(info.st_ctimespec.tv_nsec)]
        }
        for attempt in 1... {
            let before = file.isExact ? try state() : []
            // Only what is in it: neither a lock nor the permissions of the original.
            guard copyfile(file.original, copy, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_EXCL)) == 0 else { throw BookFiles.failure("Copying", file.original) }
            whileCopying?(file.original)
            if try !file.isExact || state() == before { return }
            BookFiles.remove(copy)
            guard attempt < 3 else { throw BookError.invalidChange("“\((file.original as NSString).lastPathComponent)” changed while it was copied. Try again.") }
        }
    }
    /// For tests: called when the bytes are copied, before it is looked whether the original is still the same.
    @TaskLocal static var whileCopying: (@Sendable (String) -> Void)?
    /// Of two copies with one name, each in its folder, only the folders have names of their own.
    private func place(of path: String) -> String { staging + "/" + (path.split(separator: "/").dropFirst().first.map(String.init) ?? path) }
    /// The folder that a copy has for itself.
    private static func ownFolder(_ path: String) -> String? { path.split(separator: "/").count == 3 ? (path as NSString).deletingLastPathComponent : nil }

    /// Gives the copies their names. If one cannot have its, none is left.
    func moveIn(_ folder: String) throws {
        do {
            for parent in Set(paths.flatMap(BookPath.folders)).sorted() {
                let place = folder + "/" + parent
                if try BookFiles.infoIfPresent(place) == nil { try BookFiles.makeNewFolder(place, mode: 0o755) }
                guard BookFiles.isDirectory(try BookFiles.info(place)) else { throw BookError.invalidChange(parent + "/ must be a folder inside the book.") }
            }
            for path in paths {
                // The names are random: whatever has one is no other file that came in between.
                guard try BookFiles.infoIfPresent(folder + "/" + path) == nil else { throw BookFiles.failure("Copying", path, EEXIST) }
                let code = try BookFiles.move(folder + "/" + place(of: path), folder + "/" + path)
                guard code == 0 else { throw BookFiles.failure("Copying", path, code) }
            }
            for parent in Set(paths.flatMap(BookPath.folders)) { try BookFiles.syncDirectory(folder + "/" + parent) }
        } catch {
            takeBack(in: folder)
            throw error
        }
        _ = rmdir(folder + "/" + staging)
    }
    /// Nothing of it stays.
    func takeBack(in folder: String) {
        for path in paths { Self.remove(path, in: folder) }
        clear(folder)
        forget()
    }
    private static func remove(_ path: String, in folder: String) {
        BookFiles.remove(folder + "/" + path)
        // Only when nothing else is in it.
        if let own = ownFolder(path) { _ = rmdir(folder + "/" + own) }
    }
    private func clear(_ folder: String) {
        for name in (try? BookFiles.names(in: folder + "/" + staging)) ?? [] { BookFiles.remove(folder + "/" + staging + "/" + name) }
        _ = rmdir(folder + "/" + staging)
    }
    private func forget() { BookFiles.remove(record) }

    private func isListed(_ path: String, _ manifests: [Data]) -> Bool { Self.id(path).map { id in manifests.contains { $0.range(of: Data(id.utf8)) != nil } } ?? true }
    func has(_ files: [FileToCopy]) -> Bool { paths == files.map(\.path) }
    func isListed(in manifests: [Data]) -> Bool { paths.contains { isListed($0, manifests) } }
    /// Drops the record once the book on disk, with these manifests, lists one of its files. False while it does not.
    func settled(_ manifests: [Data]) -> Bool {
        guard isListed(in: manifests) else { return false }
        forget()
        return true
    }

    /// Ends the imports that a crash cut short. Only by the writer, once an interrupted save is finished.
    static func recover(_ folder: String, _ state: StateFolder) throws {
        for name in try BookFiles.names(in: state.path) where matches(name, stagingName + stem + #"\.json"#) {
            let record = state.path + "/" + name
            guard let value = try state.bytes(name).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }), value["version"] as? Int == 1,
                  let staging = value["staging"] as? String, matches(staging, NSRegularExpression.escapedPattern(for: BookPath.stagingPrefix + stagingName) + stem + #"\.tmp"#),
                  let targets = value["targets"] as? [String], targets.allSatisfy({ id($0) != nil }) else { continue }
            let manifests = try BookPath.manifests.compactMap { try BookDisk.manifest($0, in: folder) }
            guard manifests.count == BookPath.manifests.count else { return }
            let own = BookImport(staging: staging, paths: targets, record: record)
            // Not through a link that has taken the place of a folder.
            for path in targets where !own.isListed(path, manifests) && BookPath.folders(of: path).allSatisfy({ (try? BookFiles.info(folder + "/" + $0)).map(BookFiles.isDirectory) == true }) {
                remove(path, in: folder)
            }
            if (try BookFiles.infoIfPresent(folder + "/" + staging)).map(BookFiles.isDirectory) == true { own.clear(folder) }
            own.forget()
        }
    }
}

/// A file outside the book that the user chose for one of its sources.
public struct SourceGrant: Equatable, Sendable {
    /// `photo:<id>`, `markdown:<id>` or `file:<id>`.
    public let key: String
    /// Its real path.
    public let path: String
    /// Of a parameter file: the extensions that the template's parameters accept, each with its full stop.
    public let accept: [String]?
    public init(key: String, path: String, accept: [String]? = nil) { (self.key, self.path, self.accept) = (key, path, accept) }

    private static let keptFolders = 8
    /// `approvals.json` with these, as desktop/source-access.ts writes it. `folder` is one that the user chose to look for originals in: the latest few are kept, the
    /// latest last. Whatever else is in the file stays.
    static func adding(_ grants: [SourceGrant], folder: String?, forgetting: [String] = [], to file: Data?) -> Data {
        var entries = file.flatMap(JSONObject.init)?.ordered ?? []
        entries.removeAll { entry in forgetting.contains { entry.key == "folder:" + $0 } }
        func json(_ path: String, _ accept: [String]? = nil) -> Data {
            var out = Data("{\"path\":".utf8) + JSONObject.quoted(path)
            if let accept { out += Data(",\"accept\":[".utf8) + Data(accept.map(JSONObject.quoted).joined(separator: Data(",".utf8))) + Data("]".utf8) }
            return out + Data("}".utf8)
        }
        for grant in grants {
            let value = json(grant.path, grant.accept)
            if let at = entries.firstIndex(where: { $0.key == grant.key }) { entries[at].value = value } else { entries.append((grant.key, value)) }
        }
        if let folder {
            let prefix = "folder:"
            entries.removeAll { $0.key == prefix + folder }
            let older = entries.map(\.key).filter { $0.hasPrefix(prefix) }.dropLast(keptFolders - 1)
            entries.removeAll { older.contains($0.key) }
            entries.append((prefix + folder, json(folder)))
        }
        return Data("{".utf8) + Data(entries.map { JSONObject.quoted($0.key) + Data(":".utf8) + $0.value }.joined(separator: Data(",".utf8))) + Data("}".utf8)
    }
}
