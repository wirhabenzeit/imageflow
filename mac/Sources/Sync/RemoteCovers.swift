import Foundation
import ImageFlowBookCore

// The picture of a book's cover, for a list of the books on a remote (`SyncRemote.library`). A commit names it.

extension SyncRemote {
    public static let maximumCoverSize = 240_000
    /// Whether these may be a whole JPEG, as Electron's `isCoverJpeg`. Whoever shows it decodes it with care: any Mac of the account can have written it.
    static func isCover(_ bytes: Data) -> Bool {
        bytes.count > 4 && bytes.count <= maximumCoverSize && bytes.starts(with: [0xFF, 0xD8, 0xFF]) && bytes.suffix(2).elementsEqual([0xFF, 0xD9])
    }

    /// The cover of a listed book; nil when it has none, or it has not arrived or is damaged.
    public func cover(of listing: Listing) async throws -> Data? {
        for tip in listing.tips.reversed() {
            guard let digest = tip.coverDigest else { continue }
            do { if let bytes = try await blob(.cover(tip.bookID, digest: digest)), Self.isCover(bytes) { return bytes } } catch SyncRemoteError.damaged { continue }
        }
        return nil
    }
    /// The Mac that sent the latest version, as its user knows it. A commit does not say: it is known only when that version has an original that is new.
    public func mac(of listing: Listing) async throws -> String? {
        guard let tip = listing.tips.last else { return nil }
        func named(_ commit: CommitHeader) async throws -> [NamedOriginal] {
            guard let bytes = try await blob(.content(commit.bookID, digest: commit.stateDigest)) else { throw SyncFormatError.incomplete }
            return try StateBlob.read(Array(bytes), digest: commit.stateDigest).named?.entries.map(\.value) ?? []
        }
        do {
            let new = try await named(tip).filter { $0.by != nil }
            guard !new.isEmpty else { return nil }
            var known: Set<String> = []
            for parent in tip.parents {
                guard let commit = try await commit(tip.bookID, parent) else { return nil }
                known.formUnion(try await named(commit).map(\.digest))
            }
            return new.filter { !known.contains($0.digest) }.max { $0.at < $1.at }?.by?.text
        } catch is SyncFormatError { return nil } catch SyncRemoteError.damaged { return nil }
    }
}
