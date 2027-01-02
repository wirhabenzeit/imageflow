import CoreGraphics
import Foundation
import ImageIO
import Synchronization

/// The pictures the editor draws from, kept on disk between launches: the asset strip's thumbnails and the screen
/// previews, made by ImageIO (`<key>-thumb.jpg`). They are this app's own, in its Caches folder; an app that was given a folder has them there (`Cache/renditions`). Those for print have a name of their own (`-print`, `PrintRendition`): earlier versions wrote `-export` with halved colours.
final class PictureRenditions: Sendable {
    static let maximumBytes = 512 * 1024 * 1024
    /// Part of every key: of what is made from an original, and from a stored preview. Raise them when what is made changes, in size, colour or quality; all of it is then made anew as it is
    /// needed, and the old files go by their last use. This app alone decides them. The names began in the Electron app, whose files were taken along, and no change has asked for others yet.
    static let version = "rendition-3", previewVersion = "proxy-v1"
    private static let quality = 0.86

    enum Kind: String, Sendable {
        case thumb, preview
        var edge: Int { self == .thumb ? 240 : PicturePreview.edge }
    }

    /// How a photo box turns its picture: mirrored first, then turned clockwise.
    struct Turn: Hashable, Sendable {
        var rotation = 0
        var mirror = false
        var isUpright: Bool { rotation == 0 && !mirror }
        fileprivate var suffix: String { isUpright ? "" : "-t\(rotation)" + (mirror ? "m" : "") }
    }

    /// The file a rendition is made from, and the key that names what is made. The key moves with the file.
    struct Source: Hashable, Sendable {
        let file: URL
        let key: String
        fileprivate let stamp: String
        /// The digest of a stored preview, which may be replaced by a better one.
        fileprivate var preview: String?

        /// A stored preview, standing in for a picture without a file or a missing original.
        init?(preview digest: String, in store: PicturePreviewStore) {
            guard let file = store.path(digest), let info = FileStamp(file) else { return nil }
            self.init(preview: digest, at: file, info)
        }
        private init(preview digest: String, at file: URL, _ info: FileStamp) {
            // Not its times: they say when it was last used.
            let identity = "\(info.inode):\(info.size)"
            self.file = file; stamp = identity; preview = digest
            key = Self.key(preview: digest, identity: identity)
        }

        static func key(preview digest: String, identity: String) -> String { PictureHash.sha256("\(digest):\(PictureRenditions.previewVersion):\(identity)") }
        static func key(original path: String, stamp: String) -> String { PictureHash.sha256("\(path):\(stamp):\(PictureRenditions.version)") }
        static func key(stored digest: String) -> String { PictureHash.sha256(digest + ":" + PictureRenditions.version) }

        /// A file on this Mac, by its real path.
        init?(original: URL) {
            guard let file = original.realPath, let info = FileStamp(file), info.isFile else { return nil }
            self.file = file; stamp = info.text
            key = Self.key(original: file.path, stamp: info.text)
        }

        /// The book's own copy of an original, by the digest it is stored under: it never changes.
        init?(stored digest: String, at file: URL) {
            guard let info = FileStamp(file), info.isFile else { return nil }
            self.file = file; stamp = info.text
            key = Self.key(stored: digest)
        }

        /// This, or the preview that has taken its place since. An original that changed is another picture: it stays.
        fileprivate var current: Source {
            guard let preview, !isUnchanged else { return self }
            for type in ["jpg", "png"] {
                let file = file.deletingPathExtension().appendingPathExtension(type)
                if let info = FileStamp(file), info.isFile { return Source(preview: preview, at: file, info) }
            }
            return self
        }

        fileprivate var isUnchanged: Bool {
            guard let now = FileStamp(file) else { return false }
            return now.text == stamp || "\(now.inode):\(now.size)" == stamp
        }
    }

    struct Failure: LocalizedError { let errorDescription: String?; init(_ text: String) { errorDescription = text } }

    let folder: URL
    let atOnce: Int
    private let work: PictureWorkQueue
    /// Whole originals, each of some hundred megabytes while it is drawn.
    private let printing = PictureWorkQueue(atOnce: 3)
    private let making = Mutex<[String: (job: UInt64, task: Task<URL, Error>)]>([:])

    static func folder(userData: URL) -> URL { userData.appendingPathComponent("Cache/renditions", isDirectory: true) }

    /// Eight at once took 0.6 of the time of four on 12 cores; two cores stay free for the page.
    init(folder: URL, atOnce: Int = min(8, max(2, ProcessInfo.processInfo.activeProcessorCount - 2))) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder.realPath ?? folder
        self.atOnce = max(1, atOnce)
        work = PictureWorkQueue(atOnce: self.atOnce)
    }

    /// One that was made before, without waiting.
    func stored(_ source: Source, _ kind: Kind, turn: Turn = Turn()) -> URL? { stored(Self.name(source.current, kind, turn)) }
    private func stored(_ name: String) -> URL? {
        for type in ["jpg", "png"] {
            let file = folder.appendingPathComponent(name + "." + type)
            guard let info = FileStamp(file), info.isFile else { continue }
            // `prune` goes by last use. Once a day is enough to tell.
            if Date().timeIntervalSince1970 - info.used > 24 * 60 * 60 { utimensat(AT_FDCWD, file.path, nil, AT_SYMLINK_NOFOLLOW) }
            return file
        }
        return nil
    }

    private static func name(_ source: Source, _ kind: Kind, _ turn: Turn) -> String { source.key + "-" + kind.rawValue + turn.suffix }

    /// The rendition's file, made where there is none. What is asked for twice is made once, at the more urgent priority;
    /// one that waits no longer does not stop it for the other.
    func rendition(_ source: Source, _ kind: Kind, turn: Turn = Turn(), priority: PictureWorkQueue.Priority = 1) async throws -> URL {
        let source = source.current
        do { return try await rendition(of: source, kind, turn, priority) }
        catch {
            // The preview was replaced while it was read.
            let now = source.current
            guard now.key != source.key, !Task.isCancelled else { throw error }
            return try await rendition(of: now, kind, turn, priority)
        }
    }

    private func rendition(of source: Source, _ kind: Kind, _ turn: Turn, _ priority: PictureWorkQueue.Priority) async throws -> URL {
        let name = Self.name(source, kind, turn)
        return try await made(name, on: work, priority) { try self.make(source, kind, turn, name) }
    }

    /// For print: the picture turned, in sRGB, `width` pixels across where it has more; the file itself where that is just this.
    func print(_ source: Source, width: Int?, turn: Turn = Turn()) async throws -> URL {
        let source = source.current
        guard source.isUnchanged else { throw Failure("The original photo changed. Reload the book.") }
        guard let image = CGImageSourceCreateWithURL(source.file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, CGImageSourceGetPrimaryImageIndex(image), nil) as? [CFString: Any], let stored = PicturePreview.pixelSize(image) else {
            throw Failure(source.file.lastPathComponent + " is not a picture macOS can read.")
        }
        let lies = properties[kCGImagePropertyOrientation] as? Int ?? 1 >= 5
        let width = PrintRendition.scaled(lies ? (stored.height, stored.width) : stored, turn, to: width)
        if width == nil, turn.isUpright, PrintRendition.isUsable(asItIs: properties, type: CGImageSourceGetType(image) as String?) { return source.file }
        let name = source.key + "-print" + (width.map { "-\($0)" } ?? "") + turn.suffix
        return try await made(name, on: printing, 1) { try self.makePrint(source, width, turn, name) }
    }

    private func made(_ name: String, on work: PictureWorkQueue, _ priority: PictureWorkQueue.Priority, _ make: @escaping @Sendable () throws -> URL) async throws -> URL {
        if let file = stored(name) { return file }
        let task: Task<URL, Error> = making.withLock { making in
            if let own = making[name] { work.raise(own.job, to: priority); return own.task }
            let job = work.newID()
            let task = Task { [self] in
                defer { self.making.withLock { _ = $0.removeValue(forKey: name) } }
                return try await work.run(id: job, priority: priority, make)
            }
            making[name] = (job, task)
            return task
        }
        return try await task.value
    }

    /// The strip's thumbnails: those on disk first, then the others as they are made, `atOnce` at a time. Ending the
    /// stream starts no more.
    func thumbnails(_ sources: [(id: String, source: Source)], priority: PictureWorkQueue.Priority = 1) -> AsyncStream<(id: String, file: Result<URL, Error>)> {
        AsyncStream { continuation in
            let task = Task(priority: .userInitiated) { [self] in
                var missing: [(id: String, source: Source)] = []
                for item in sources {
                    if Task.isCancelled { break }
                    if let file = stored(item.source, .thumb) { continuation.yield((item.id, .success(file))) } else { missing.append(item) }
                }
                await forEachPicture(missing, atOnce: atOnce) { item in
                    do { continuation.yield((item.id, .success(try await self.rendition(item.source, .thumb, priority: priority)))) }
                    catch { continuation.yield((item.id, .failure(error))) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func make(_ source: Source, _ kind: Kind, _ turn: Turn, _ name: String) throws -> URL {
        guard source.isUnchanged else { throw Failure("The original photo changed. Reload the book.") }
        guard let image = CGImageSourceCreateWithURL(source.file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatus(image) == .statusComplete, let decoded = PicturePreview.decode(image, at: kind.edge) else {
            throw Failure(source.file.lastPathComponent + " is not a picture macOS can read.")
        }
        let transparent = Self.isTransparent(decoded)
        return try write(PicturePreview.encode(try Self.drawn(decoded, turn, transparent: transparent), as: transparent ? .png : .jpeg, quality: Self.quality), of: source, name, transparent)
    }
    private func makePrint(_ source: Source, _ width: Int?, _ turn: Turn, _ name: String) throws -> URL {
        guard source.isUnchanged else { throw Failure("The original photo changed. Reload the book.") }
        guard let image = CGImageSourceCreateWithURL(source.file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatus(image) == .statusComplete, let decoded = PicturePreview.decode(image, at: nil) else {
            throw Failure(source.file.lastPathComponent + " is not a picture macOS can read.")
        }
        let transparent = Self.isTransparent(decoded)
        var drawn = try Self.drawn(decoded, turn, transparent: transparent)
        if let width { drawn = try PrintRendition.scale(drawn, to: width, transparent: transparent) }
        return try write(transparent ? PicturePreview.encode(drawn, as: .png, quality: 1) : FullColorJPEG.encode(drawn, quality: PrintRendition.quality), of: source, name, transparent, isForPrint: true)
    }
    private static func isTransparent(_ image: CGImage) -> Bool { ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) }

    private func write(_ data: Data, of source: Source, _ name: String, _ transparent: Bool, isForPrint: Bool = false) throws -> URL {
        guard source.isUnchanged else { throw Failure("The original photo changed. Reload the book.") }
        // The system may clear a folder of caches while the app runs.
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appendingPathComponent(".render-" + UUID().uuidString.lowercased() + ".tmp")
        let file = folder.appendingPathComponent(name + (transparent ? ".png" : ".jpg"))
        do {
            try data.write(to: staging, options: .withoutOverwriting)
            // Another export will print it without a look.
            if isForPrint { try PictureCacheFolder.sync(staging) }
            guard rename(staging.path, file.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch { unlink(staging.path); throw error }
        return file
    }

    /// In sRGB, mirrored and turned; an opaque one on white.
    private static func drawn(_ image: CGImage, _ turn: Turn, transparent: Bool) throws -> CGImage {
        let width = image.width, height = image.height, quarter = turn.rotation % 180 != 0
        let size = CGSize(width: quarter ? height : width, height: quarter ? width : height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: (transparent ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue) else { throw Failure("Not enough memory to convert the picture.") }
        if !transparent { context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); context.fill(CGRect(origin: .zero, size: size)) }
        context.interpolationQuality = .high
        switch turn.rotation {
        case 90: context.translateBy(x: 0, y: CGFloat(width)); context.rotate(by: -.pi / 2)
        case 180: context.translateBy(x: CGFloat(width), y: CGFloat(height)); context.rotate(by: .pi)
        case 270: context.translateBy(x: CGFloat(height), y: 0); context.rotate(by: .pi / 2)
        default: break
        }
        if turn.mirror { context.translateBy(x: CGFloat(width), y: 0); context.scaleBy(x: -1, y: 1) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let made = context.makeImage() else { throw Failure("The picture could not be converted.") }
        return made
    }

    private static let names = try! NSRegularExpression(pattern: #"^[a-f0-9]{64}-(?:thumb|preview|export|print)(?:-\d+)?(?:-t\d+m?)?\.(?:jpg|png)$"#)

    /// By last use. A list that lacks one of its own then has it made again. Also what a crash left half-written over a day ago.
    func prune(maximumBytes: Int = PictureRenditions.maximumBytes) {
        let day = Date().addingTimeInterval(-24 * 60 * 60).timeIntervalSince1970
        PictureCacheFolder.prune(folder, maximumBytes: maximumBytes, abandoned: { $0.hasPrefix(".render-") && $0.hasSuffix(".tmp") }, before: day) {
            Self.names.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil
        }
    }
}
