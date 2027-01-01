import Foundation
import Synchronization

/// The original of a source that is not in the book's folder, for a copy that is to have all its files.
public struct CollectedOriginal: Sendable {
    public let kind: FileSource.Kind, id: String
    /// Where the copy has it, in its folder.
    public let path: String
    /// The file to copy; nil of a text, whose `contents` these are.
    public let file: URL?, contents: Data?
    /// As its library has them.
    public let title: String?, caption: String?
}

public struct UncollectedOriginals: LocalizedError, Equatable {
    public let names: [String]
    public var errorDescription: String? {
        "Not all files can be included. Locate or restore: " + names.prefix(8).joined(separator: ", ") + (names.count > 8 ? " and \(names.count - 8) more" : "") + "."
    }
    public var recoverySuggestion: String? { "Without “Include all files” the copy links them as this book does." }
}

extension OpenBookPictures {
    /// The originals of all that the book links or has from a library (`collectSources` of desktop/source-actions.ts). Those a library makes go into `folder`, which is the caller's to delete.
    /// `mirrored`: the copy that the book keeps of a linked text or file whose original is away. All or nothing: throws the names of those that cannot be had.
    public func collect(into folder: URL, mirrored: @escaping @Sendable (_ key: String) -> Data?, progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void) async throws -> [CollectedOriginal] {
        var found: [CollectedOriginal] = [], missing: [String] = []
        let sources = linkedSources(), originals = await originals(), linked = await linked(), details = await details()
        for source in sources {
            let name = FileName.readable(source.name), path = Self.place(source.kind, source.id, name)
            if source.kind == .photo {
                guard let file = originals[source.id], Self.isThere(details[source.id]?.state) else { missing.append(name); continue }
                found.append(CollectedOriginal(kind: .photo, id: source.id, path: path, file: file, contents: nil, title: nil, caption: nil))
            } else {
                guard let contents = linked[source.key].flatMap({ $0.state == .available ? $0.contents : nil }) ?? mirrored(source.key) else { missing.append(name); continue }
                var file: URL?
                if source.kind == .file {
                    file = folder.appendingPathComponent(UUID().uuidString)
                    try contents.write(to: file!)
                }
                found.append(CollectedOriginal(kind: source.kind, id: source.id, path: path, file: file, contents: file == nil ? contents : nil, title: nil, caption: nil))
            }
        }
        let provided = library(details.keys.sorted())
        missing += provided.filter { !Self.isThere(details[$0.id]?.state) }.map { $0.locator.name ?? $0.id }
        guard missing.isEmpty else { throw UncollectedOriginals(names: missing) }
        guard !provided.isEmpty else { return found }
        let made = MadeOriginals()
        progress(0, provided.count)
        await makeOriginals(of: provided, staging: folder) { id, answer in
            if case .file(let file) = answer, file.before.contentKey == file.after.contentKey { made.add(id, file.file) }
            progress(made.answered(), provided.count)
        }
        try Task.checkCancellation()
        let files = made.all
        for picture in provided {
            let name = picture.locator.name ?? picture.id
            guard let file = files[picture.id] else { missing.append(name); continue }
            // Named after the photo, with the type of what the library made of it.
            found.append(CollectedOriginal(kind: .photo, id: picture.id, path: Self.place(.photo, picture.id, FileName.stem(name) + FileName.dotted(file.lastPathComponent)), file: file, contents: nil,
                                           title: details[picture.id]?.title, caption: details[picture.id]?.caption))
        }
        guard missing.isEmpty else { throw UncollectedOriginals(names: missing) }
        return found
    }

    /// Its preview may still be on its way.
    private static func isThere(_ state: PictureReport.State?) -> Bool { state == .available || state == .pending }
    /// `managedCopy`: a folder of its own, so that the file keeps its name.
    private static func place(_ kind: FileSource.Kind, _ id: String, _ name: String) -> String {
        kind.folder + "/" + id + "-" + UUID().uuidString.lowercased().prefix(8) + "/" + FileName.stored(name)
    }
}

extension PictureLocator {
    fileprivate var name: String? { switch self { case .photos(_, _, let name), .lightroom(_, _, let name): name } }
}

private final class MadeOriginals: Sendable {
    private struct State {
        var files: [String: URL] = [:], count = 0
    }
    private let state = Mutex(State())
    var all: [String: URL] { state.withLock { $0.files } }
    func add(_ id: String, _ file: URL) { state.withLock { $0.files[id] = file } }
    func answered() -> Int { state.withLock { $0.count += 1; return $0.count } }
}
