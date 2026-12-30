import Foundation
import ImageFlowLocations

/// Another name for a text or parameter file that is stored in a book, looked at before anything is changed (`renameSource` of desktop/source-actions.ts). The copy keeps the id in front
/// of its name, its folder and its extension.
public struct FileRename: Equatable, Sendable {
    /// Relative to the book, as the book has them.
    public let from: String, path: String

    /// nil when the file has this name already. Throws a `SourceProblem` with why it cannot have it. `folder` is the book's.
    public init?(_ source: FileSource, to requested: String, in folder: String) throws {
        guard source.kind != .photo else { throw SourceProblem("A photo is named by its title. Change the title in the Inspector.") }
        guard !source.isLinked else { throw SourceProblem("A linked file keeps the name of its original. Copy it into the book to rename it.") }
        let stored = FileName.last(source.path), current = FileName.readable(stored), prefix = String(stored.dropLast(current.count)), type = FileName.dotted(current)
        var name = FileName.stored(requested.trimmingCharacters(in: .whitespacesAndNewlines))
        name = String(name.drop { $0 == "." || $0.isWhitespace })
        if !type.isEmpty, FileName.type(name) != type.lowercased() { name += type }
        guard !name.isEmpty, name != type else { throw SourceProblem("Enter a name.") }
        guard name.utf16.count <= 200 else { throw SourceProblem("Choose a shorter name.") }
        // By their bytes: an accent may be composed in one and not in the other.
        if name.utf8.elementsEqual(current.utf8) { return nil }
        let parent = (source.path as NSString).deletingLastPathComponent
        (from, path) = (source.path, parent + "/" + prefix + name)
        let folder = URL(fileURLWithPath: folder).realPath?.path ?? folder

        // Where it is really, also if a folder on the way has been replaced by a link.
        let found: FileSource.Found
        do { found = try source.find(in: folder, SourceLocations()).get() } catch { throw SourceProblem(error.text) }
        guard let real = URL(fileURLWithPath: folder + "/" + parent).realPath?.path, let root = URL(fileURLWithPath: folder + "/" + source.kind.folder).realPath?.path,
              real == (found.file.path as NSString).deletingLastPathComponent, real == root || real.hasPrefix(root + "/") else {
            throw SourceProblem("This asset is not stored in the book’s own folder.")
        }
        // The file the book names, never what it points to.
        var own = stat(), other = stat()
        guard lstat(real + "/" + stored, &own) == 0, own.st_mode & S_IFMT == S_IFREG else { throw SourceProblem("This asset is a link; it cannot be renamed here.") }
        // The name may be taken by this very file, as when only the case changes on a volume that ignores it.
        if lstat(real + "/" + prefix + name, &other) == 0, other.st_ino != own.st_ino || other.st_dev != own.st_dev { throw SourceProblem("Another asset already has this name.") }
    }
}

extension FileSource {
    /// The text or parameter file with this id in a `project.json`.
    public static func document(_ id: String, in project: Data, _ locations: SourceLocations = SourceLocations()) -> FileSource? {
        all(project: project, photos: Data("{}".utf8), locations).sorted { $0.kind == .markdown && $1.kind != .markdown }.first { $0.id == id }
    }
}
