import Foundation
import ImageIO
import Synchronization

/// An original for print: the picture source, and its size as it stands upright.
public struct PrintOriginal: Sendable {
    public let source: PictureSource, width: Int, height: Int

    /// Nil when the file is no picture. Not for the main thread.
    init?(_ source: PictureSource) {
        guard let image = CGImageSourceCreateWithURL(source.file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let stored = PicturePreview.pixelSize(image) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(image, CGImageSourceGetPrimaryImageIndex(image), nil) as? [CFString: Any]
        let lies = properties?[kCGImagePropertyOrientation] as? Int ?? 1 >= 5
        (self.source, width, height) = (source, lies ? stored.height : stored.width, lies ? stored.width : stored.height)
    }
}

extension OpenBookPictures {
    /// The full-resolution originals of these pictures that can be had now: a file from its place, a library's picture from `PictureOriginalStore`, or made by the library
    /// where it has changed since or was never printed. The others are left out, and are printed from their previews. `folder` is for what is being made, and is the
    /// caller's to delete when the print is done. `progress`: of those the libraries make.
    public func printOriginals(of ids: Set<String>, into folder: URL, progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void) async -> [String: PrintOriginal] {
        let reports = await reports(ids).filter { $0.value.state == .available }
        let files = await originals().filter { reports[$0.key] != nil }
        let found = PrintOriginals(), kept = originalStore
        await forEachPicture(Array(files), atOnce: 4) { id, file in
            await offMainThread { found.add(id, PictureSource(original: file).flatMap(PrintOriginal.init)) }
        }
        let provided = library(reports.keys.filter { files[$0] == nil }), revisions = await revisions(of: provided)
        await forEachPicture(provided, atOnce: 4) { picture in
            guard let revision = revisions[picture.id] else { return }
            await offMainThread { found.add(picture.id, kept.original(of: picture.locator, revision).flatMap(PrintOriginal.init)) }
        }
        var wanted = provided.filter { found.all[$0.id] == nil }
        let total = wanted.count
        if total > 0 { progress(0, total) }
        // One that changed while it was made is another picture than the library has now, and is asked for again (desktop/materialized-photos.ts).
        for _ in 0..<Self.attempts where !wanted.isEmpty && !Task.isCancelled {
            let changed = PrintOriginals(), locators = Dictionary(wanted.map { ($0.id, $0.locator) }, uniquingKeysWith: { first, _ in first })
            await makeOriginals(of: wanted, staging: folder) { id, made in
                if case .file(let file) = made, let locator = locators[id] {
                    guard file.before.printKey(in: locator.provider) == file.after.printKey(in: locator.provider) else { return changed.mark(id) }
                    await offMainThread { found.add(id, kept.keep(file.file, of: locator, file.after).flatMap(PrintOriginal.init)) }
                }
                found.mark(id)
                progress(found.marked.count, total)
            }
            let again = changed.marked
            wanted = wanted.filter { again.contains($0.id) }
        }
        return found.all
    }
    /// How often a picture is asked for that keeps changing.
    private static let attempts = 3
}

/// Reading, moving and flushing files blocks: away from the main thread and from Swift's own small pool of threads.
private func offMainThread(_ body: @escaping @Sendable () -> Void) async {
    await withCheckedContinuation { continuation in DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: body()) } }
}

private final class PrintOriginals: Sendable {
    private struct State {
        var found: [String: PrintOriginal] = [:]
        var ids: Set<String> = []
    }
    private let state = Mutex(State())
    var all: [String: PrintOriginal] { state.withLock { $0.found } }
    var marked: Set<String> { state.withLock { $0.ids } }
    func add(_ id: String, _ original: PrintOriginal?) { state.withLock { $0.found[id] = original } }
    func mark(_ id: String) { state.withLock { _ = $0.ids.insert(id) } }
}
