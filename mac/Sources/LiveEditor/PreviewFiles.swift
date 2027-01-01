import Foundation
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowUI

/// Serializes all preview file writes and immediate cache hard-links for one window on a dedicated off-main FIFO
/// queue. `write` runs where its caller does, so it takes its place in the queue before the caller suspends: write order on
/// disk matches main-actor state order, and cache hard-links always capture the exact file written by that job.
public final class PreviewFileWriter: Sendable {
    public struct CacheLink: Sendable {
        let cache: PreviewCache
        let index: Int
        let spread: String?
        let identity: PreviewCache.Identity
    }

    private struct Job: Sendable {
        let png: Data
        let places: SheetPlaces?
        let file: URL
        let cacheLink: CacheLink?
    }

    private let queue = DispatchQueue(label: "ch.wirhabenzeit.imageflow.preview-writer", qos: .userInitiated)

    public init() {}

    public func write(_ png: Data, places: SheetPlaces?, to file: URL, cacheLink: CacheLink? = nil, isolation: isolated (any Actor)? = #isolation) async throws -> SheetItem {
        let job = Job(png: png, places: places, file: file, cacheLink: cacheLink)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    try job.png.write(to: job.file, options: .atomic)
                    job.places?.keep(with: job.file)
                    if let link = job.cacheLink {
                        link.cache.linkOrStore(from: job.file, png: job.png, places: job.places,
                                               index: link.index, spread: link.spread, identity: link.identity)
                    }
                    let item: SheetItem
                    if let size = PreviewImage.pngDimensions(job.png) {
                        item = SheetItem(url: job.file, pixelSize: size)
                    } else {
                        item = SheetItem(url: job.file)
                    }
                    continuation.resume(returning: item)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

/// Which write of each preview file came last, and who made it. The pages of a preview pass and a capture of the live sheet write at the same time, each
/// another sheet mostly: what one of them does is noted for its own file and says nothing of the others.
public struct PreviewWrites {
    public enum Source: Sendable { case pass, capture }
    public struct Token: Equatable, Sendable {
        public let file: URL
        fileprivate let number: Int
    }
    private var latest: [URL: (number: Int, source: Source)] = [:]

    public init() {}

    /// Claims the next write of `file`: every one before it is out of date from now on.
    public mutating func begin(_ file: URL, by source: Source) -> Token {
        let number = (latest[file]?.number ?? 0) + 1
        latest[file] = (number, source)
        return Token(file: file, number: number)
    }

    public func isLatest(_ token: Token) -> Bool { latest[token.file]?.number == token.number }
    /// Whether the last write of `file` was of a capture.
    public func isCaptured(_ file: URL) -> Bool { latest[file]?.source == .capture }
}
