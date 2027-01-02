import Foundation

/// The one storage that this Mac's books sync through.
public enum SyncSetting: Equatable, Sendable {
    case folder(URL)
    case iCloud

    init?(json: Any?) {
        guard let json = json as? [String: Any] else { return nil }
        switch json["kind"] as? String {
        case "folder":
            guard let path = json["path"] as? String, path.hasPrefix("/") else { return nil }
            self = .folder(URL(fileURLWithPath: path, isDirectory: true))
        case "icloud": self = .iCloud
        default: return nil
        }
    }
    var json: [String: String] {
        switch self {
        case .folder(let folder): return ["kind": "folder", "path": folder.path]
        case .iCloud: return ["kind": "icloud"]
        }
    }
    /// What the user calls it.
    public var name: String {
        switch self {
        case .folder(let folder): return folder.lastPathComponent
        case .iCloud: return "iCloud"
        }
    }

    public struct Refusal: Error, Equatable, LocalizedError {
        public let errorDescription: String?
        public init(errorDescription: String?) { self.errorDescription = errorDescription }
    }
    /// The folder that the user chose. Throws when it is no place for books to sync to.
    public static func choosing(_ folder: URL) throws -> SyncSetting {
        let folder = URL(fileURLWithPath: folder.resolvingSymlinksInPath().standardizedFileURL.path, isDirectory: true)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { throw Refusal(errorDescription: "There is no folder at \(folder.path).") }
        // A book would be sent into itself, again and again.
        guard !isInsideBook(folder) else { throw Refusal(errorDescription: "“\(folder.lastPathComponent)” is inside a book. Choose a sync folder outside every book.") }
        return .folder(folder)
    }
    /// Whether the folder is a book, or in one.
    public static func isInsideBook(_ folder: URL) -> Bool {
        var place = URL(fileURLWithPath: folder.resolvingSymlinksInPath().standardizedFileURL.path, isDirectory: true)
        while place.path != "/" {
            let isBook = ["project.json", "photos.json"].allSatisfy { FileManager.default.fileExists(atPath: place.appendingPathComponent($0).path) }
            if isBook || place.pathExtension.lowercased() == "imageflow" { return true }
            place.deleteLastPathComponent()
        }
        return false
    }
}
