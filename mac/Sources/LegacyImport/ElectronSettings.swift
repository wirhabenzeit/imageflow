import Foundation
import ImageFlowLibrary
import ImageFlowSettings

/// The settings of the Electron app (`settings.json` beside this app's own), of which this app begins with what it has a setting for.
enum ElectronSettings {
    /// Only as long as this app has no settings of its own, so it happens once. A value that cannot be read keeps its default, as the Electron app has it. Returns what was taken
    /// over, by its keys. Without an Electron app nothing is written.
    @discardableResult
    static func takeOver(into settings: NativeSettings) throws -> [String] {
        let file = settings.file
        guard !FileManager.default.fileExists(atPath: file.path), let data = try? Data(contentsOf: file.deletingLastPathComponent().appendingPathComponent("settings.json")),
              let old = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        var mine: [String: Any] = [:]
        // `system` is what this app has without a choice.
        if let appearance = old["appearance"] as? String, ["light", "dark"].contains(appearance) { mine["appearance"] = appearance }
        if old["agentAccess"] as? Bool == true { mine["agentAccess"] = true }
        for key in ["keepOriginals", "syncAutomatically", "automaticUpdates"] where old[key] as? Bool == false { mine[key] = false }
        // Betas before 1.0.0 wrote their own channel without being asked. Beta counts as chosen only if a version did that knew better (`updateChannelGraduated` in desktop/settings.ts).
        if let channel = old["updateChannel"] as? String, channel == "stable" || channel == "beta" && old["updateChannelGraduated"] as? Bool == true { mine["updateChannel"] = channel }
        if let sync = sync(old) { mine["sync"] = sync }
        // Also when there was nothing to take: what is changed in the other app later is no longer looked at.
        try settings.update { $0 = mine }
        // This app keeps some of it elsewhere. What is cut off here goes on with the next start, which finds the file.
        settings.migrate()
        return mine.keys.sorted()
    }

    /// The storage, if books sync with it there. None while the question of a version before #307, which books sync, was never answered: that app syncs none until then
    /// (`settleSyncSetup` in desktop/sync-start.ts), and here those that have a record of syncing would start. None either if that app cannot read it (`applyPatch` in desktop/settings.ts).
    private static func sync(_ old: [String: Any]) -> [String: String]? {
        guard let sync = old["sync"] as? [String: Any], old["syncBooksUnchosen"] as? Bool != true else { return nil }
        switch sync["kind"] as? String {
        case "icloud": return sync.count == 1 ? ["kind": "icloud"] : nil
        case "folder":
            guard sync.count == 2, let path = sync["path"] as? String, path.hasPrefix("/"), path.utf16.count <= 4096 else { return nil }
            return ["kind": "folder", "path": path]
        default: return nil
        }
    }
}

/// The books that the Electron app opened last (`recent-documents.json` beside this app's settings), the latest first. Only read.
enum ElectronRecents {
    struct Entry: Decodable { let id: String, path: String, title: String, openedAt: String, cover: String?, bookId: String? }

    /// Entries that cannot be read are left out.
    static func read(_ folder: URL) -> [Entry] {
        struct Lenient: Decodable {
            let value: Entry?
            init(from decoder: Decoder) throws { value = try? Entry(from: decoder) }
        }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("recent-documents.json")), let old = try? JSONDecoder().decode([Lenient].self, from: data) else { return [] }
        return old.compactMap(\.value).filter { $0.path.hasPrefix("/") && UUID(uuidString: $0.id) != nil }
    }

    static func books(_ folder: URL) -> [(book: RecentBook, cover: Data?)] {
        read(folder).map { one in
            // A data URL.
            let cover = one.cover.flatMap { text in text.firstIndex(of: ",").flatMap { Data(base64Encoded: String(text[text.index(after: $0)...])) } }
            return (RecentBook(id: one.id, folder: URL(fileURLWithPath: one.path, isDirectory: true), title: one.title, openedAt: LibraryTime.date(one.openedAt) ?? .distantPast,
                               bookID: one.bookId?.lowercased()), cover)
        }
    }
}
