import Foundation
import Synchronization

/// The full-size pictures that a library made for print, in `<userData>/Cache/originals`: a raw photo takes Lightroom some seconds, and the next export of the book wants the same
/// one again. A picture is found by where it is and by the revision it was made at, so one that has changed since is not. It is a cache: what `prune` evicts is made again.
final class PictureOriginalStore: Sendable {
    /// Some hundred photos of 24 megapixels.
    static let maximumStoreBytes = 5 * 1024 * 1024 * 1024

    let folder: URL
    private struct State {
        /// What this run of the app has printed from stays: a print may still read it.
        var inUse: Set<String> = []
        /// Those of them whose time of last use is written.
        var touched: Set<String> = []
        /// The files that were found whole, as they were then.
        var whole: [String: String] = [:]
    }
    private let state = Mutex(State())
    /// Held while a picture gets its name.
    private let naming = Mutex(())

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
        return PictureHash.sha256(place) + "-" + PictureHash.sha256(revisions.printKey(in: locator.provider))
    }

    /// The picture as it was made at this revision, or nil. One that is not whole, as after a power loss, is none.
    func original(of locator: PictureLocator, _ revisions: PictureRevisions) -> PictureSource? {
        let name = Self.name(locator, revisions)
        state.withLock { _ = $0.inUse.insert(name) }
        for type in ["jpg", "png"] {
            let file = folder.appendingPathComponent(name + "." + type)
            guard let stamp = FileStamp(file), stamp.isFile else { continue }
            if state.withLock({ $0.whole[file.path] != stamp.text }) {
                guard let bytes = try? Data(contentsOf: file, options: .mappedIfSafe), PicturePreview.isWhole(bytes) else { continue }
            }
            return state.withLock { state in
                // `prune` evicts first what nobody looked at. Once, and before anybody has the file: whoever draws from it sees that it was touched.
                if state.touched.insert(name).inserted, Date().timeIntervalSince1970 - stamp.used > 24 * 60 * 60 { utimensat(AT_FDCWD, file.path, nil, AT_SYMLINK_NOFOLLOW) }
                state.whole[file.path] = FileStamp(file)?.text
                return source(name, file)
            }
        }
        return nil
    }

    /// Takes the picture a library made. Where it cannot be kept, as on a full disk, it is printed from where it is. Nil for one that is not whole. If there is one of this name by now, of the
    /// same photo under another ID or for another window, that one is it: a print may be reading it.
    func keep(_ made: URL, of locator: PictureLocator, _ revisions: PictureRevisions) -> PictureSource? {
        guard let bytes = try? Data(contentsOf: made, options: .mappedIfSafe), let type = PicturePreview.type(of: bytes), PicturePreview.isWhole(bytes) else { return nil }
        let name = Self.name(locator, revisions), file = folder.appendingPathComponent(name + (type == .jpeg ? ".jpg" : ".png"))
        state.withLock { _ = $0.inUse.insert(name) }
        // By way of a file beside it: the staging folder may be on another disk.
        // The system may clear a folder of caches while the app runs.
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appendingPathComponent(".original-" + UUID().uuidString.lowercased() + ".tmp")
        do {
            try FileManager.default.moveItem(at: made, to: staging)
            try PictureCacheFolder.sync(staging)
            let there = try naming.withLock { _ in
                let there = original(of: locator, revisions)
                guard there != nil || rename(staging.path, file.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                return there
            }
            if let there {
                unlink(staging.path)
                return there
            }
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
        // Asked and removed in one step: an export that finds a file has said so before it looks.
        func evict(_ file: URL) { state.withLock { state in if !state.inUse.contains(file.deletingPathExtension().lastPathComponent) { unlink(file.path) } } }
        var newest: [Substring: (file: URL, made: Int64)] = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            guard let own = Self.own(name), let stamp = FileStamp(folder.appendingPathComponent(name)) else { continue }
            let picture = own.prefix(64), file = folder.appendingPathComponent(name)
            guard let other = newest[picture] else { newest[picture] = (file, stamp.modified); continue }
            let older = other.made < stamp.modified ? other.file : file
            if other.made < stamp.modified { newest[picture] = (file, stamp.modified) }
            evict(older)
        }
        let day = Date().addingTimeInterval(-24 * 60 * 60).timeIntervalSince1970
        PictureCacheFolder.prune(folder, maximumBytes: maximumBytes, abandoned: { $0.hasPrefix(".original-") && $0.hasSuffix(".tmp") }, before: day, evict: evict) { name in
            Self.own(name).map { own in state.withLock { !$0.inUse.contains(own) } } ?? false
        }
    }
    /// The name without its ending, of a file that is of this store.
    private static func own(_ name: String) -> String? {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false), digests = parts[0].split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 2 && (parts[1] == "jpg" || parts[1] == "png") && digests.count == 2 && digests.allSatisfy(PictureHash.isDigest) ? String(parts[0]) : nil
    }
}
