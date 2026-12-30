import Foundation
import ImageFlowBook
import ImageFlowBookCore

/// A snapshot that Electron had staged when its pull was cut off: `SyncedSnapshot`, and what is known of the pictures.
struct StagedSnapshot: StagedState, @unchecked Sendable {
    // Unchecked, since the core's records are objects. Nobody else has this one, and it is only read.
    private let blob: StateBlob
    private let book: SyncedSnapshot
    init(_ blob: StateBlob) throws { (self.blob, book) = (blob, try SyncedSnapshot(blob.book, keepsOrder: false)) }

    var content: [String: String] { book.content }
    func manifests(project: Data, photos: Data) throws -> (project: Data, photos: Data) { try book.manifests(project: project, photos: photos) }
    func ownedFiles(_ project: Data) throws -> [String] { try book.ownedFiles(project) }
    func stateRevision(project: Data, photos: Data, files: [String: ContentReading], template: [String: ContentReading]) throws -> String {
        try book.stateRevision(project: project, photos: photos, files: files, template: template)
    }

    func photos(_ photos: Data) throws -> (ids: Set<String>, digests: [String: String]) {
        let ids = try Self.index(photos).entries.map(\.0), facts = blob.facts
        let digests = ids.compactMap { id in facts.object(id)?.string("digest").map { (id, $0) } }
        return (Set(ids), Dictionary(digests) { one, _ in one })
    }
    func pictureFacts(photos: Data, here: Data?, keepLocal: Set<String>) throws -> [String: Data?] {
        let facts = PulledFacts.merged(photos: try Self.index(photos), here: here.map(Array.init), remote: blob.facts, keepLocal: keepLocal)
        return Dictionary(try facts.map { ($0.id, try $0.fact.map { Data(try CanonicalJSON.bytes(.object($0))) }) }) { one, _ in one }
    }
    private static func index(_ photos: Data) throws -> JObject { try LegacySchema.parsePhotos(JSONParser.parse(Array(photos))) }
}

struct StagedSnapshots: StagedStateReader {
    func state(_ bytes: Data, digest: String) throws -> any StagedState {
        do { return try StagedSnapshot(try StateBlob.read(Array(bytes), digest: digest)) } catch SyncFormatError.newer {
            throw BookError.unreadable(file: "The new version", reason: "This book was synced by a newer version of ImageFlow than this one. Update ImageFlow to open it.")
        }
    }
    func check(project: Data, photos: Data) throws { _ = try LegacySchema.load(project: Array(project), photos: Array(photos)) }
    func ownedFiles(_ project: Data) throws -> [String] { try SyncedSnapshot.ownedFiles(project) }
    func stateRevision(project: Data, photos: Data, files: [String: ContentReading], template: [String: ContentReading]) throws -> String {
        try SyncedSnapshot.stateRevision(project: project, photos: photos, files: files, template: template)
    }
}
