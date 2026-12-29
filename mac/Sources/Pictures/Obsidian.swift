import Foundation

/// A folder of notes of Obsidian, which opens them itself (desktop/providers/file-apps/obsidian.ts).
public enum Obsidian {
    /// Its address for a file in one of its vaults: a folder above has its settings. Only looks for those.
    /// Nil on an iPad, where an app cannot look into the folders above a file.
    public static func address(of path: String) -> URL? {
        #if os(macOS)
        var folder = (path as NSString).deletingLastPathComponent
        while true {
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: folder + "/.obsidian", isDirectory: &isFolder), isFolder.boolValue { break }
            let above = (folder as NSString).deletingLastPathComponent
            if above == folder || above.isEmpty { return nil }
            folder = above
        }
        var address = URLComponents()
        (address.scheme, address.host) = ("obsidian", "open")
        address.percentEncodedQuery = "path=" + (path.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_.~"))) ?? "")
        return address.url
        #else
        return nil
        #endif
    }
}
