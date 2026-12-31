import Foundation
import ImageFlowBook
import ImageFlowBookCore

/// A snapshot, from a remote or a merge, as `BookSession.takeIn` takes it: the document core's answers to what the store asks about it.
///
/// One of the newest format is written as it is, and converts a book that is not. An older one goes into a converted book in the newest format, too: no version takes a book back to an older one.
public struct SyncedSnapshot: SyncedBook, @unchecked Sendable {
    // Unchecked, since the core's records are objects. These are copies that nobody else has, and are only read.
    private let version: BookVersion
    public let content: [String: String]
    private let keepsOrder: Bool

    /// Throws for a version with two paths that are one to the store, which knows accents by their meaning and not by their bytes.
    /// `keepsOrder`: whether what is new goes into the order of this Mac's files (`MemberOrder`). Electron does not: a pull that it began ends with the bytes it wrote down.
    public init(_ version: BookVersion, keepsOrder: Bool = true) throws {
        self.keepsOrder = keepsOrder
        self.version = BookVersion(project: version.project.clone(), photos: version.photos.clone(), content: version.content.clone())
        let entries = version.content.entries.map { ($0.key, $0.value.string ?? "") }
        content = Dictionary(entries) { one, _ in one }
        if content.count != entries.count { throw SyncRefusal.invalid("Two of its files have the same name.") }
    }

    public func manifests(project here: Data, photos herePhotos: Data) throws -> (project: Data, photos: Data) {
        let isLegacy = try Self.isLegacy(here)
        guard isLegacy, version.isLegacy else {
            // The members of a book that was just converted are in the order they had, too.
            let old = try BookSchema.load(project: Array(here), photos: Array(herePhotos)), made = version.converted()
            let new = try BookSchema.load(project: JSONText.file(made.project), photos: JSONText.file(made.photos))
            func bytes(_ new: JObject, _ old: JObject, _ file: Data) throws -> Data {
                try !isLegacy && CanonicalJSON.bytes(.object(new)) == CanonicalJSON.bytes(.object(old)) ? file : Data(JSONText.file(MemberOrder.ordered(new, like: old)))
            }
            return (try bytes(new.project, old.project, here), try bytes(new.photos, old.photos, herePhotos))
        }
        let old = try LegacySchema.load(project: Array(here), photos: Array(herePhotos))
        let adopted = PortableManifests.adopted(project: version.project, photos: version.photos, here: old)
        let new = try LegacySchema.load(project: JSONText.file(adopted.project), photos: JSONText.file(adopted.photos))
        func bytes(_ new: JObject, _ old: JObject, _ file: Data) throws -> Data {
            try CanonicalJSON.bytes(.object(new)) == CanonicalJSON.bytes(.object(old)) ? file : Data(JSONText.file(keepsOrder ? MemberOrder.ordered(new, like: old) : new))
        }
        return (try bytes(new.project, old.project, here), try bytes(new.photos, old.photos, herePhotos))
    }

    public func ownedFiles(_ project: Data) throws -> [String] { try Self.ownedFiles(project) }
    public static func ownedFiles(_ project: Data) throws -> [String] {
        try SyncState.ownedFiles(ofProject: Array(project))
    }
    private static func isLegacy(_ project: Data) throws -> Bool { BookVersion.isLegacy(try JSONParser.parse(Array(project))) }

    public func stateRevision(project: Data, photos: Data, files: [String: FileReading], template: [String: FileReading]) throws -> String {
        try Self.stateRevision(project: project, photos: photos, files: files, template: template)
    }
    static func stateRevision(project: Data, photos: Data, files: [String: FileReading], template: [String: FileReading]) throws -> String {
        try state(project: project, photos: photos, files: files, template: template).revision
    }
    /// The state of a book whose files gave this. Of two paths that differ only in how an accent is composed one counts, as they are one to the store.
    public static func state(project: Data, photos: Data, files: [String: FileReading], template: [String: FileReading]) throws -> SyncState {
        func readings(_ files: [String: FileReading]) -> [ExactString: FileReading] {
            Dictionary(files.map { (ExactString($0.key), $0.value) }) { one, _ in one }
        }
        return try SyncState.read(project: Array(project), photos: Array(photos), files: readings(files), template: readings(template))
    }
}
