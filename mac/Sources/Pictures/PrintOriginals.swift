import Foundation
import ImageIO

/// An original for print: the picture source, and its size as it stands upright.
public struct PrintOriginal: Sendable {
    public let source: PictureSource, width: Int, height: Int

    /// Nil when the file is not there or is no picture. Not for the main thread.
    init?(_ file: URL) {
        guard let source = PictureSource(original: file), let image = CGImageSourceCreateWithURL(source.file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let stored = PicturePreview.pixelSize(image) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(image, CGImageSourceGetPrimaryImageIndex(image), nil) as? [CFString: Any]
        let lies = properties?[kCGImagePropertyOrientation] as? Int ?? 1 >= 5
        (self.source, width, height) = (source, lies ? stored.height : stored.width, lies ? stored.width : stored.height)
    }
}

extension OpenBookPictures {
    /// The full-resolution originals of these pictures that can be had now: a file from its place, a library's picture made by the library into `folder`, which is the
    /// caller's to delete. The others are left out, and are printed from their previews. `progress`: of those the libraries make.
    public func printOriginals(of ids: Set<String>, into folder: URL, progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void) async -> [String: PrintOriginal] {
        let reports = await reports(ids).filter { $0.value.state == .available }
        let files = await originals().filter { reports[$0.key] != nil }
        let found = PrintOriginals()
        await forEachPicture(Array(files), atOnce: 4) { id, file in
            await offMainThread { found.add(id, PrintOriginal(file)) }
        }
        let provided = await library(reports.keys.filter { files[$0] == nil })
        guard !provided.isEmpty else { return found.all }
        progress(0, provided.count)
        await makeOriginals(of: provided, staging: folder) { id, made in
            // One that changed while it was made is another picture than the pages show.
            if case .file(let file) = made, file.before.contentKey == file.after.contentKey { await offMainThread { found.add(id, PrintOriginal(file.file)) } }
            progress(found.answered(), provided.count)
        }
        return found.all
    }
}

private func offMainThread(_ body: @escaping @Sendable () -> Void) async { await Task.detached(priority: .userInitiated, operation: body).value }

private final class PrintOriginals: @unchecked Sendable {
    private let lock = NSLock()
    private var found: [String: PrintOriginal] = [:]
    private var count = 0
    var all: [String: PrintOriginal] { lock.withLock { found } }
    func add(_ id: String, _ original: PrintOriginal?) { lock.withLock { found[id] = original } }
    func answered() -> Int { lock.withLock { count += 1; return count } }
}
