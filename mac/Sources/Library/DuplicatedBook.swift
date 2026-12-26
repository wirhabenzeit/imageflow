import Foundation
import ImageFlowBook
import ImageFlowBookCore

/// What a duplicate has that the book has not (`saveDocumentCopy` of desktop/source-actions.ts).
public enum DuplicatedBook {
    /// A source that is not in the book's folder, with its original: a file to copy, or the contents of a text.
    public struct Original: Sendable {
        public let source: CollectedSource, file: URL?, contents: Data?
        public init(_ source: CollectedSource, file: URL?, contents: Data?) { (self.source, self.file, self.contents) = (source, file, contents) }
    }
    struct Changed: LocalizedError { var errorDescription: String? { "The files of the book changed while the copy was being made. Duplicate it again." } }

    /// `title`: of the copy. `originals`: of all that the book links or has from a library, so that the copy has every file itself; nil for a copy that links them, too.
    /// Throws if the book, which may have been edited since they were collected, has others by now.
    public static func changes(to book: BookSnapshot, title: String, originals: [Original]?) throws -> CopyChanges {
        if let originals, try CopiedManifests.elsewhere(project: book.project, photos: book.photos) != Set(originals.map(\.source.key)) { throw Changed() }
        var changes = CopyChanges(documents: book.documents, isWhole: originals != nil)
        let manifests = try CopiedManifests.of(project: book.project, photos: book.photos, title: title, collected: originals?.map(\.source))
        (changes.documents["project.json"], changes.documents["photos.json"]) = (manifests.project, manifests.photos)
        for original in originals ?? [] {
            if let contents = original.contents { changes.documents[original.source.path] = contents } else if let file = original.file { changes.files.append(FileToCopy(original: file.path, path: original.source.path)) }
        }
        return changes
    }

    /// “Summer” is copied as “Summer Copy”.
    public static func title(of title: String) -> String { title.trimmingCharacters(in: .whitespacesAndNewlines) + " Copy" }
}
