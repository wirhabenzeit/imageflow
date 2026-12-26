import Foundation

/// Something about the sync of the library that the user should know, above what the Templates window says of its last command.
public struct LibrarySyncNotice: Equatable, Identifiable, Sendable {
    public enum Answer: String, Sendable {
        /// Makes the library and the storage one (`LibrarySync.syncHere`).
        case syncHere = "Sync Templates Here"
        /// The user has read it.
        case ok = "OK"
        public var help: String {
            switch self { case .syncHere: "Merges this Mac’s imported templates with the ones synced through this account or folder."; case .ok: "Hide this message" }
        }
    }
    public let words: String, details: [String], isProblem: Bool, answer: Answer?
    public var id: String { words }
}

extension LibrarySyncStatus {
    /// `names`: the templates' names by their IDs, for those that the library has.
    private static func quoted(_ id: String, _ names: [String: String]) -> String { "“" + (names[id] ?? id) + "”" }
    private func failures(_ names: [String: String]) -> String? {
        guard let first = failed.first else { return nil }
        if failed.count == 1 { return "The template " + Self.quoted(first.template, names) + " was not synced. " + first.message }
        return "\(failed.count) templates were not synced: " + failed.map { Self.quoted($0.template, names) }.joined(separator: ", ") + "."
    }
    private static let otherRemote = "Template sync is paused: this Mac’s library last synced with another account or sync folder."

    /// How it stands, in a line for Settings › Sync; nil while there is no storage.
    public func line(names: [String: String] = [:]) -> (text: String, isProblem: Bool)? {
        guard isOn else { return nil }
        if pause == .otherRemote { return (Self.otherRemote, true) }
        if let problem { return (problem, true) }
        if let failures = failures(names) { return (failures, true) }
        // A look that finds nothing is not worth a word each time.
        if lastSynced == nil { return (isSyncing ? "Syncing…" : "Not synced yet", false) }
        return ("Up to date", false)
    }

    /// For the Templates window. That the storage cannot be reached is not about the templates, and is not said here.
    public func notices(names: [String: String] = [:]) -> [LibrarySyncNotice] {
        var notices: [LibrarySyncNotice] = []
        if !lost.isEmpty {
            let all = lost.map { Self.quoted($0, names) }.joined(separator: ", ")
            let words = lost.count == 1 ? "The template \(all) was changed on another Mac, too, and that change was kept. The version of this Mac is in the Trash."
                : "The templates \(all) were changed on another Mac, too, and those changes were kept. The versions of this Mac are in the Trash."
            notices.append(LibrarySyncNotice(words: words, details: [], isProblem: false, answer: .ok))
        }
        guard isOn else { return notices }
        if pause == .otherRemote { notices.append(LibrarySyncNotice(words: Self.otherRemote, details: [], isProblem: true, answer: .syncHere)) } else if pause != nil, let problem {
            notices.append(LibrarySyncNotice(words: problem, details: [], isProblem: true, answer: nil))
        } else if let words = failures(names) {
            notices.append(LibrarySyncNotice(words: words, details: failed.count == 1 ? [] : failed.map { Self.quoted($0.template, names) + ": " + $0.message }, isProblem: true, answer: nil))
        }
        return notices
    }
}
