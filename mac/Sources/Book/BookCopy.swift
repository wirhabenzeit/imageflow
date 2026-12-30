import Foundation

/// What a copy has in place of what the book has: Duplicate.
public struct CopyChanges: Sendable {
    /// All documents of the copy.
    public var documents: [String: Data]
    /// Files from elsewhere that it has besides, each where nothing of the book is.
    public var files: [FileToCopy]
    /// It links nothing any more, so it needs neither the copies that a book keeps of its linked files nor the user's permission to read them.
    public var isWhole: Bool
    public init(documents: [String: Data], files: [FileToCopy] = [], isWhole: Bool = false) { (self.documents, self.files, self.isWhole) = (documents, files, isWhole) }
}

/// What the user allowed a book, as its state on this Mac has it: `approvals.json` and `locations.json`.
struct BookAllowances: Equatable, Sendable {
    var approvals: Data?
    var places: Data?
}
extension BookAllowances {
    init(_ state: StateFolder) throws { self.init(approvals: try state.bytes(BookClaim.approvals), places: try state.bytes(BookClaim.places)) }
}

/// A copy of an open book as a book of its own. On APFS the files are clones, which take no time and no space.
struct BookCopy {
    /// nil when the book's folder is missing: then only its documents are written.
    var source: String?
    /// The book as the session holds it, unsaved edits included.
    let documents: [String: Data]
    /// Also the files that a save or a pull has moved aside, of a folder in which one was cut off.
    var withAsides = false
    /// Names in the folder that the copy does without.
    var leavingOut: Set<String> = []
    /// Writes more into the folder, before the documents: what a new book begins with, or the originals that a copy takes in.
    var fill: ((_ folder: String) throws -> Void)?

    /// A hidden folder beside its place, in which the copy is made. Electron names its own so, too.
    static let prefix = ".imageflow-create-"

    /// `allowed`: what the user allows the copy from the start. `sync`: what the record of its sync begins with (`SyncRecord.ofCopy`).
    func write(to url: URL, allowed: BookAllowances = BookAllowances(), sync: Data? = nil, _ locations: BookLocations) throws {
        let parent = try BookFiles.realPath(url.deletingLastPathComponent().path)
        let target = parent + "/" + url.lastPathComponent
        if let source, (parent + "/").hasPrefix(source + "/") { throw BookError.invalidChange("A book cannot be copied into itself.") }
        guard try BookFiles.infoIfPresent(target) == nil else { throw BookFiles.failure("Creating", target, EEXIST) }
        let id = BookFiles.newName(), staged = parent + "/" + Self.prefix + BookFiles.newName()
        try BookFiles.makeNewFolder(staged, mode: 0o755)
        var state: StateFolder?
        do {
            let (made, lock) = try BookClaim.begin(id, at: target, in: staged, allowed: allowed, sync: sync, locations)
            defer { withExtendedLifetime(lock) {} }
            state = made
            if let source {
                try copy(source, staged, without: leavingOut)
                if withAsides { for name in try BookFiles.names(in: source) where BookPath.isKept(name) || BookPath.isAside(name) { try copyFile(source + "/" + name, staged + "/" + name) } }
            }
            try fill?(staged)
            let copied = try BookDisk.read(URL(fileURLWithPath: staged, isDirectory: true)).documents
            var wanted = documents
            wanted[BookPath.project] = wanted[BookPath.project].map { BookFormat.with(id: id, $0) }
            let changes = Set(copied.keys).union(wanted.keys).map { FileChange(path: $0, before: copied[$0], after: wanted[$0]) }
            // One by one: nobody knows the folder yet, and it is removed if anything fails.
            for change in BookSaver.ordered(changes) { try BookSaver(folder: staged, state: nil).save([change]) }
            let disk = try BookDisk.read(URL(fileURLWithPath: staged, isDirectory: true))
            var home = try BookHome.read(made)!
            try home.note(disk, in: staged, id: id, template: try BookHome.template(of: disk, in: staged))
            // Never over something that appeared meanwhile.
            guard try BookSaver(folder: staged, state: nil).exclusiveRename(staged, target) else { throw BookFiles.failure("Creating", target, EEXIST) }
            // The copy is there. What fails now is made up for when a book is opened.
            try? BookFiles.syncDirectory(parent)
            (home.path, home.creating) = (target, nil)
            try? home.write(made.path)
        } catch {
            try? FileManager.default.removeItem(atPath: staged)
            if let state { try? FileManager.default.removeItem(atPath: state.path) }
            throw error
        }
    }

    /// Has the copy take these files in.
    mutating func take(_ files: [FileToCopy]) {
        fill = { [self] folder in
            for file in files {
                let place = folder + "/" + file.path
                guard BookPath.resourceFolders.contains(where: { file.path.hasPrefix($0 + "/") }), !file.path.split(separator: "/").contains("..") else { throw BookError.invalidChange("\(file.path) is no place for a file.") }
                try FileManager.default.createDirectory(atPath: (place as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                // Without links: the copy has the file itself.
                try copyFile(BookFiles.realPath(file.original), place)
            }
        }
    }

    /// A copy that is interrupted begins again, a few times.
    private func copyFile(_ from: String, _ to: String) throws {
        var problem: Error?
        let isCopied = BookFiles.call(.write, to) {
            do {
                try FileManager.default.copyItem(atPath: from, toPath: to)
                return true
            } catch {
                problem = error
                let isTransient = BookFiles.isTransient(error)
                if isTransient { unlink(to) }
                errno = isTransient ? EAGAIN : EIO
                return false
            }
        }
        if !isCopied { throw problem ?? BookFiles.failure("Copying", from) }
    }

    private func copy(_ folder: String, _ target: String, without: Set<String> = []) throws {
        for name in try BookFiles.names(in: folder) where !BookPath.ignores(name) && !without.contains(name) {
            let (from, to) = (folder + "/" + name, target + "/" + name)
            if BookFiles.isDirectory(try BookFiles.info(from)) {
                try BookFiles.makeNewFolder(to, mode: 0o755)
                try copy(from, to)
            } else {
                try copyFile(from, to)
            }
        }
    }
}
