import Foundation
import ImageFlowBookCore

/// The version of a pull that the app before this one staged and did not finish (`FormerApp.resumePull`): `SyncedSnapshot`, and what is known of the pictures.
public struct StagedSnapshot: SyncedBook {
    private let facts: Record
    private let book: SyncedSnapshot
    init(_ blob: StateBlob) throws { (facts, book) = (blob.facts, try SyncedSnapshot(blob.book, keepsOrder: false)) }

    public var content: [String: String] { book.content }
    public func manifests(project: Data, photos: Data) throws -> (project: Data, photos: Data) { try book.manifests(project: project, photos: photos) }
    public func ownedFiles(_ project: Data) throws -> [String] { try book.ownedFiles(project) }
    public func stateRevision(project: Data, photos: Data, files: [String: FileReading], template: [String: FileReading]) throws -> String {
        try book.stateRevision(project: project, photos: photos, files: files, template: template)
    }

    /// What the version knows of its pictures, for a book with this `photos.json`: the ids of the photos in it, and the digest of the original of each that has one.
    public func photos(_ photos: Data) throws -> (ids: Set<String>, digests: [String: String]) {
        let ids = try Self.index(photos).keys.map(\.text), facts = facts
        let digests = ids.compactMap { id in facts[id]?.record?.string("digest").map { (id, $0) } }
        return (Set(ids), Dictionary(digests) { one, _ in one })
    }
    /// The entries of `assets-meta.json` after the pull, by photo; nil for one that goes. `here`: the file as it is. `keepLocal`: photos whose original
    /// changed on this Mac, of which its own entry stays.
    public func pictureFacts(photos: Data, here: Data?, keepLocal: Set<String>) throws -> [String: Data?] {
        let facts = PulledFacts.merged(photos: try Self.index(photos), here: here.map(Array.init), remote: facts, keepLocal: keepLocal)
        return Dictionary(try facts.map { ($0.id, try $0.fact.map { Data(try CanonicalJSON.bytes(.record($0))) }) }) { one, _ in one }
    }
    private static func index(_ photos: Data) throws -> Record { try LegacySchema.parsePhotos(Array(photos)) }
}

/// What the store asks of such a pull besides its files. A protocol for the tests of the store, which have one that reads nothing.
public protocol StagedStateReader: Sendable {
    /// Throws a `BookError` where another version of the app could read it, and any other error where none ever will.
    func state(_ bytes: Data, digest: String) throws -> StagedSnapshot
    /// Throws if this is no book.
    func check(project: Data, photos: Data) throws
    /// As in `SyncedBook`, of the book on this Mac.
    func ownedFiles(_ project: Data) throws -> [String]
    func stateRevision(project: Data, photos: Data, files: [String: FileReading], template: [String: FileReading]) throws -> String
}

struct StagedSnapshots: StagedStateReader {
    func state(_ bytes: Data, digest: String) throws -> StagedSnapshot {
        do { return try StagedSnapshot(try StateBlob.read(Array(bytes), digest: digest)) } catch SyncFormatError.newer {
            throw BookError.unreadable(file: "The new version", reason: "This book was synced by a newer version of ImageFlow than this one. Update ImageFlow to open it.")
        }
    }
    func check(project: Data, photos: Data) throws { _ = try LegacySchema.load(project: Array(project), photos: Array(photos)) }
    func ownedFiles(_ project: Data) throws -> [String] { try SyncedSnapshot.ownedFiles(project) }
    func stateRevision(project: Data, photos: Data, files: [String: FileReading], template: [String: FileReading]) throws -> String {
        try SyncedSnapshot.stateRevision(project: project, photos: photos, files: files, template: template)
    }
}
