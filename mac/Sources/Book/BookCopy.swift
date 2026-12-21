import Foundation

/// A copy of an open book as a book of its own. On APFS the files are clones, which take no time and no space.
struct BookCopy {
    let source: String
    /// The book as the session holds it, unsaved edits included.
    let documents: [String: Data]

    /// `state` and `locations` are the source's; without `locations` nothing is written outside the copy.
    func write(to url: URL, approvals state: StateFolder?, in locations: BookLocations?) throws {
        let parent = try BookFiles.realPath(url.deletingLastPathComponent().path)
        let target = parent + "/" + url.lastPathComponent
        guard !(parent + "/").hasPrefix(source + "/") else { throw BookError.invalidChange("A book cannot be copied into itself.") }
        guard try BookFiles.infoIfPresent(target) == nil else { throw BookFiles.failure("Creating", target, EEXIST) }
        let id = BookFiles.newName()
        let staged = parent + "/.imageflow-create-" + BookFiles.newName()
        guard mkdir(staged, 0o755) == 0 else { throw BookFiles.failure("Creating", target) }
        do {
            try copy(source, staged)
            let copied = try BookDisk.read(URL(fileURLWithPath: staged, isDirectory: true)).documents
            var wanted = documents
            wanted[BookPath.project] = wanted[BookPath.project].map { BookFormat.with(id: id, $0) }
            let changes = Set(copied.keys).union(wanted.keys).map { FileChange(path: $0, before: copied[$0], after: wanted[$0]) }
            // One by one: nobody knows the folder yet, and it is removed if anything fails.
            for change in BookSaver.ordered(changes) { try BookSaver(folder: staged, state: nil).save([change]) }
            if let locations {
                try FileManager.default.createDirectory(at: locations.books, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                // Whoever opens a book meanwhile removes state that is not complete.
                let turn = try FileLock(locations.books.path + "/claims.lock", patience: 30, otherwise: .busy)
                defer { withExtendedLifetime(turn) {} }
                try BookClaim.build(locations.books.path + "/new-" + id) { folder in
                    if let approvals = try state?.bytes(BookClaim.approvals) { try BookClaim.put(approvals, folder, BookClaim.approvals) }
                    try BookHome(id: id, path: target, folder: try FolderIdentity(staged), content: "").write(folder)
                }
            }
            // Never over something that appeared meanwhile.
            guard try BookSaver(folder: staged, state: nil).exclusiveRename(staged, target) else { throw BookFiles.failure("Creating", target, EEXIST) }
            try BookFiles.syncDirectory(parent)
        } catch {
            try? FileManager.default.removeItem(atPath: staged)
            if let locations { try? FileManager.default.removeItem(atPath: locations.books.path + "/new-" + id) }
            throw error
        }
    }

    private func copy(_ folder: String, _ target: String) throws {
        for name in try BookFiles.names(in: folder) where !BookPath.ignores(name) {
            let (from, to) = (folder + "/" + name, target + "/" + name)
            if BookFiles.isDirectory(try BookFiles.info(from)) {
                guard mkdir(to, 0o755) == 0 else { throw BookFiles.failure("Creating", to) }
                try copy(from, to)
            } else {
                try FileManager.default.copyItem(atPath: from, toPath: to)
            }
        }
    }
}
