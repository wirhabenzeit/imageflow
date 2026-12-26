import Foundation

/// What the sync of a book has to know of its pictures (`ObservedPhotos` of desktop/sync-engine.ts), as plain values.
public struct PicturesForSync: Equatable, Sendable {
    public struct File: Equatable, Sendable { public let digest: String, url: URL }
    /// The marks a library shows of a photo now (ADR 0014).
    public struct Marks: Equatable, Sendable {
        /// The SHA-256 of all of them together, as the Electron app makes it (`declaredProperties` of src/source-properties.ts).
        public let digest: String
        /// Those there are, by their key in `extra`, as a JSON object.
        public let values: Data
        /// Every key that is a mark, in whatever library.
        public static let keys = ["rating", "flag", "color", "colorLabel", "favorite"]
    }
    /// The photos that are files and can be read now, with what is in the file: only where that is known of just this file.
    public internal(set) var files: [String: File] = [:]
    /// Of the photos in a library that has answered, whose fact is of what the library shows and whose preview is here: the SHA-256 of what names their content there.
    public internal(set) var keys: [String: String] = [:]
    /// Of the photos in a library that has answered, and that have a fact.
    public internal(set) var marks: [String: Marks] = [:]
    /// The linked texts and parameter files that can be read now, by key.
    public internal(set) var linked: Set<String> = []
}

/// The previews on this Mac, by the digest of the picture.
public struct PicturePreviews: Sendable {
    let store: PicturePreviewStore
    /// A JPEG or a PNG.
    public func bytes(_ digest: String) -> Data? { store.bytes(digest) }
    public func has(_ digest: String) -> Bool { store.path(digest) != nil }
    /// Refuses anything but a whole JPEG or PNG.
    public func put(_ bytes: Data, of digest: String) throws { try store.put(digest, bytes) }
}

extension PictureLibraries {
    public var previews: PicturePreviews { PicturePreviews(store: store) }
}
extension PicturesForSync.Marks {
    init(_ extra: [String: PictureJSON]?, _ provider: PictureProviderKind) throws {
        let marks = PictureFact.marks(extra, provider)
        var declared: [String: PictureJSON] = [:]
        if let rating = marks["rating"] { declared["lightroom:rating"] = .object(["kind": .string("stars"), "value": rating]) }
        if let flag = marks["flag"] { declared["lightroom:flag"] = .object(["kind": .string("flag"), "value": flag]) }
        if let color = marks["color"] {
            var mark: [String: PictureJSON] = ["kind": .string("color"), "value": color]
            mark["label"] = marks["colorLabel"]
            declared["lightroom:color"] = .object(mark)
        }
        if marks["favorite"] != nil { declared["photos:favorite"] = .object(["kind": .string("heart")]) }
        // Sorted, and without white space: `canonicalJson`.
        digest = try PictureHash.sha256(declared.isEmpty ? Data() : PictureJSON.object(declared).data())
        values = try PictureJSON.object(marks).data()
    }
}
