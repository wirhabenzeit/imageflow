import Foundation
import ImageFlowBook
import ImageFlowBookCore

/// A snapshot, from a remote or a merge, as `BookSession.takeIn` takes it: the document core's answers to what the store asks about it.
public struct SyncedSnapshot: SyncedBook, @unchecked Sendable {
    // Unchecked, since the core's records are objects. These are copies that nobody else has, and are only read.
    private let project: JObject, photos: JObject
    public let content: [String: String]
    private let keepsOrder: Bool

    /// Throws for a version with two paths that are one to the store, which knows accents by their meaning and not by their bytes.
    /// `keepsOrder`: whether what is new goes into the order of this Mac's files (`PortableManifests.ordered`). Electron does not: a pull that it began ends with the bytes it wrote down.
    public init(_ version: BookVersion, keepsOrder: Bool = true) throws {
        self.keepsOrder = keepsOrder
        (project, photos) = (version.project.clone(), version.photos.clone())
        let entries = version.content.entries.map { ($0.key, $0.value.string ?? "") }
        content = Dictionary(entries) { one, _ in one }
        if content.count != entries.count { throw SyncRefusal.invalid("Two of its files have the same name.") }
    }

    public func manifests(project here: Data, photos herePhotos: Data) throws -> (project: Data, photos: Data) {
        let old = try LegacySchema.load(project: Array(here), photos: Array(herePhotos))
        let adopted = PortableManifests.adopted(project: project, photos: photos, here: old)
        let new = try LegacySchema.load(project: JSONText.file(adopted.project), photos: JSONText.file(adopted.photos))
        func bytes(_ new: JObject, _ old: JObject, _ file: Data) throws -> Data {
            try CanonicalJSON.bytes(.object(new)) == CanonicalJSON.bytes(.object(old)) ? file : Data(JSONText.file(keepsOrder ? PortableManifests.ordered(new, like: old) : new))
        }
        return (try bytes(new.project, old.project, here), try bytes(new.photos, old.photos, herePhotos))
    }

    public func ownedFiles(_ project: Data) throws -> [String] { try Self.ownedFiles(project) }
    static func ownedFiles(_ project: Data) throws -> [String] {
        SyncState.ownedFiles(of: try LegacySchema.parseProject(JSONParser.parse(Array(project))))
    }

    public func stateRevision(project: Data, photos: Data, files: [String: ContentReading], template: [String: ContentReading]) throws -> String {
        try Self.stateRevision(project: project, photos: photos, files: files, template: template)
    }
    static func stateRevision(project: Data, photos: Data, files: [String: ContentReading], template: [String: ContentReading]) throws -> String {
        func readings(_ files: [String: ContentReading]) -> [ExactString: FileReading] {
            Dictionary(files.map { (ExactString($0.key), $0.value.reading) }) { one, _ in one }
        }
        let manifests = try LegacySchema.load(project: Array(project), photos: Array(photos))
        return try SyncState(manifests, files: readings(files), template: readings(template)).revision
    }
}

extension ContentReading {
    fileprivate var reading: FileReading {
        switch self {
        case .digest(let digest): return .digest(digest)
        case .missing: return .missing
        case .danglingLink: return .danglingLink
        case .unreadable: return .unreadable
        }
    }
}
