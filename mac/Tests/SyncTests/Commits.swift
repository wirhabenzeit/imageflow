import XCTest
import ImageFlowBookCore
@testable import ImageFlowSync

/// A commit whose snapshot is `state`.
func commit(_ book: String, _ parents: [String] = [], id: String = UUID().uuidString.lowercased(), title: String = "Book", state: String = "state", at time: String = "2026-11-23T10:00:00.000Z", cover: String? = nil) -> CommitHeader {
    try! CommitHeader(commitID: id, bookID: book, parents: parents, bookStateRevision: SyncDigest.of(Data("revision".utf8)), createdAt: time, title: title, stateDigest: SyncDigest.of(Data(state.utf8)), coverDigest: cover)
}
extension CommitHeader {
    /// The same commit but for its title.
    func titled(_ title: String) -> CommitHeader {
        try! CommitHeader(commitID: commitID, bookID: bookID, parents: parents, bookStateRevision: bookStateRevision, createdAt: createdAt, title: title, stateDigest: stateDigest, coverDigest: coverDigest)
    }
}
