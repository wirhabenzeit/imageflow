import Foundation
import ImageFlowBook
import ImageFlowBookCore

extension SyncEngine {
    static func cover(of local: LocalBook) -> (bytes: Data, digest: String)? {
        guard let bytes = local.pictures.cover, SyncRemote.isCover(bytes) else { return nil }
        return (bytes, SyncDigest.of(bytes))
    }

    /// Whether the cover that a version names is of an older one, or it names none: it was sent before the picture was made. Told from the commits alone, so once one Mac has sent
    /// a cover for a version no other sends its own, which may differ by a few bytes.
    static func lacksCover(_ tip: CommitHeader, _ commits: [CommitHeader]) -> Bool {
        guard let cover = tip.coverDigest else { return true }
        let known = Dictionary(commits.map { ($0.commitID, $0) }) { one, _ in one }
        var waiting = tip.parents, seen: Set<String> = []
        while let next = waiting.popLast() {
            guard seen.insert(next).inserted, let commit = known[next], commit.coverDigest == cover else { continue }
            if commit.bookStateRevision != tip.bookStateRevision { return true }
            waiting += commit.parents
        }
        return false
    }
    /// The digest of this Mac's cover once it is on the remote. nil when there is none or it cannot be sent, which stops no push: the version then goes on with the last one.
    func sendCover(_ local: LocalBook) async throws -> String? {
        guard let (bytes, digest) = Self.cover(of: local) else { return nil }
        do {
            let key = try BlobKey.cover(local.id, digest: digest)
            if await !remote.lists(key) { try await remote.put(key, .bytes(bytes)) }
            return digest
        } catch let error as CancellationError { throw error } catch SyncRemoteError.bookDeleted { throw SyncRemoteError.bookDeleted } catch { return nil }
    }

    /// The cover that the latest version names, when the remote lacks it, as a clean-up took it from under the push. If this Mac has drawn another by now, the next sync sends a version that names that.
    func sendLostCover(_ local: LocalBook, _ tip: CommitHeader, _ outcome: inout SyncOutcome) async {
        guard let named = tip.coverDigest, let (bytes, digest) = Self.cover(of: local) else { return }
        do {
            let key = try BlobKey.cover(local.id, digest: named)
            guard try await !there([key], local.id, .covers).contains(key.key) else { return }
            if digest == named { try await remote.put(key, .bytes(bytes)) } else { lostCover = named }
        } catch { outcome.leftBecause = error.localizedDescription }
    }
}
