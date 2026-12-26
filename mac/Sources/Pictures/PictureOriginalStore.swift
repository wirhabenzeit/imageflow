import Foundation

/// The full-size pictures that a library made for print, in `<userData>/Cache/originals`: a raw photo takes Lightroom some seconds, and the next export of the book wants the same
/// one again. A picture is found by where it is and by the revision it was made at, so one that has changed since is not. It is a cache: what `prune` evicts is made again.
final class PictureOriginalStore: @unchecked Sendable {
    /// Some hundred photos of 24 megapixels.
    static let maximumStoreBytes = 5 * 1024 * 1024 * 1024

    let folder: URL
    private let lock = NSLock()
    /// What this run of the app has printed from stays: a print may still read it.
    private var inUse: Set<String> = []

    static func folder(userData: URL) -> URL { userData.appendingPathComponent("Cache/originals", isDirectory: true) }

    init(folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder.realPath ?? folder
    }

    /// `<picture>-<revision>`
    private static func name(_ locator: PictureLocator, _ revisions: PictureRevisions) -> String {
        let place: String
        switch locator {
        case .photos(let cloud, _, _): place = "photos:" + cloud
        case .lightroom(let catalog, let uuid, _): place = "lightroom:" + catalog.lowercased() + ":" + uuid.lowercased()
        }
        return PictureHash.sha256(place) + "-" + PictureHash.sha256(revisions.contentKey)
    }

    /// The picture as it was made at this revision, or nil.
    func original(of locator: PictureLocator, _ revisions: PictureRevisions) -> PictureSource? {
        let name = Self.name(locator, revisions)
        lock.withLock { _ = inUse.insert(name) }
        for type in ["jpg", "png"] {
            let file = folder.appendingPathComponent(name + "." + type)
            guard let stamp = FileStamp(file), stamp.isFile else { continue }
            // `prune` evicts first what nobody looked at. Not each time: whoever draws from it sees that the file was touched.
            if Date().timeIntervalSince1970 - stamp.used > 24 * 60 * 60 { utimensat(AT_FDCWD, file.path, nil, AT_SYMLINK_NOFOLLOW) }
            return source(name, file)
        }
        return nil
    }

    /// Takes the picture a library made. Where it cannot be kept, as on a full disk, it is printed from where it is. Nil for one that is not whole.
    func keep(_ made: URL, of locator: PictureLocator, _ revisions: PictureRevisions) -> PictureSource? {
        guard let bytes = try? Data(contentsOf: made, options: .mappedIfSafe), let type = PicturePreview.type(of: bytes), PicturePreview.isWhole(bytes) else { return nil }
        let name = Self.name(locator, revisions), file = folder.appendingPathComponent(name + (type == .jpeg ? ".jpg" : ".png"))
        lock.withLock { _ = inUse.insert(name) }
        // By way of a file beside it: the staging folder may be on another disk.
        let staging = folder.appendingPathComponent(".original-" + UUID().uuidString.lowercased() + ".tmp")
        do {
            try FileManager.default.moveItem(at: made, to: staging)
            guard rename(staging.path, file.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            // Moved, but not to its name.
            if FileManager.default.fileExists(atPath: staging.path) { try? FileManager.default.moveItem(at: staging, to: made) }
            return PictureSource(original: made)
        }
        return source(name, file)
    }
    /// Its renditions for print are found again too.
    private func source(_ name: String, _ file: URL) -> PictureSource? { PictureRenditions.Source(stored: name, at: file).map(PictureSource.init) }

    /// Removes the older versions of each picture, then those used longest ago, down to `maximumBytes`, and what a crash left.
    func prune(maximumBytes: Int = maximumStoreBytes) {
        let kept = lock.withLock { inUse }
        var newest: [Substring: (file: URL, made: Int64)] = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            guard let own = Self.own(name), let stamp = FileStamp(folder.appendingPathComponent(name)) else { continue }
            let picture = own.prefix(64), file = folder.appendingPathComponent(name)
            guard let other = newest[picture] else { newest[picture] = (file, stamp.modified); continue }
            let older = other.made < stamp.modified ? other.file : file
            if other.made < stamp.modified { newest[picture] = (file, stamp.modified) }
            if !kept.contains(older.deletingPathExtension().lastPathComponent) { unlink(older.path) }
        }
        let day = Date().addingTimeInterval(-24 * 60 * 60).timeIntervalSince1970
        PictureCacheFolder.prune(folder, maximumBytes: maximumBytes, abandoned: { $0.hasPrefix(".original-") && $0.hasSuffix(".tmp") }, before: day) { name in
            Self.own(name).map { !kept.contains($0) } ?? false
        }
    }
    /// The name without its ending, of a file that is of this store.
    private static func own(_ name: String) -> String? {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false), digests = parts[0].split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 2 && (parts[1] == "jpg" || parts[1] == "png") && digests.count == 2 && digests.allSatisfy(PictureHash.isDigest) ? String(parts[0]) : nil
    }
}
