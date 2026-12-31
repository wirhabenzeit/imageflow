import Foundation
import ImageFlowBookCore

/// The version of a pull that the app before this one staged (`FormerApp.resumePull`), as the document core reads it from the bytes of its state.
public protocol StagedState: SyncedBook {
    /// What the version knows of its pictures, for a book with this `photos.json`: the ids of the photos in it, and the digest of the original of each that has one.
    func photos(_ photos: Data) throws -> (ids: Set<String>, digests: [String: String])
    /// The entries of `assets-meta.json` after the pull, by photo; nil for one that goes. `here`: the file as it is. `keepLocal`: photos whose original
    /// changed on this Mac, of which its own entry stays.
    func pictureFacts(photos: Data, here: Data?, keepLocal: Set<String>) throws -> [String: Data?]
}

/// What the store cannot do itself of finishing such a pull: read a book.
public protocol StagedStateReader: Sendable {
    /// Throws a `BookError` where another version of the app could read it, and any other error where none ever will.
    func state(_ bytes: Data, digest: String) throws -> any StagedState
    /// Throws if this is no book.
    func check(project: Data, photos: Data) throws
    /// As in `SyncedBook`, of the book on this Mac.
    func ownedFiles(_ project: Data) throws -> [String]
    func stateRevision(project: Data, photos: Data, files: [String: FileReading], template: [String: FileReading]) throws -> String
}
