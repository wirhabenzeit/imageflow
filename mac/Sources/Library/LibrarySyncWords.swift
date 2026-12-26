import Foundation

/// Something about the sync of the library that the user should know, above what the Templates window says of its last command.
public struct LibrarySyncNotice: Equatable, Identifiable, Sendable {
    public enum Answer: String, Sendable {
        /// Makes the library and the storage one (`LibrarySync.syncHere`).
        case syncHere = "Sync Templates Here"
        /// The user has read it.
        case ok = "OK"
        /// Of the two templates that its `question` is about.
        case keepMine = "Keep This Mac’s", takeOther = "Use the Other"
        public var help: String {
            switch self {
            case .syncHere: "Merges this Mac’s imported templates with the ones synced through this account or folder."
            case .ok: "Hide this message"
            case .keepMine: "Sends the template of this Mac to your other Macs. Theirs goes to the Trash there."
            case .takeOther: "Replaces the template of this Mac, which goes to the Trash."
            }
        }
    }
    public let words: String, details: [String], isProblem: Bool, answers: [Answer]
    public var question: LibrarySyncQuestion?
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
        if let question = last.questions.first {
            let words = last.questions.count == 1 ? "The template \(Self.quoted(question.template, names)) differs from the one" : "\(last.questions.count) templates differ from those"
            return (words + " on your other Macs. Choose in Window → Templates.", true)
        }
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
            let words = lost.count == 1 ? "The template \(all) was changed on another Mac. The version that was on this Mac is in the Trash."
                : "The templates \(all) were changed on another Mac. The versions that were on this Mac are in the Trash."
            notices.append(LibrarySyncNotice(words: words, details: [], isProblem: false, answers: [.ok]))
        }
        guard isOn else { return notices }
        for one in pause == nil ? last.questions : [] {
            let mine = one.mine.map { "version " + $0 } ?? "cannot be loaded"
            let words = "The template \(Self.quoted(one.template, names)) on this Mac (\(mine)) differs from the one on your other Macs (version \(one.theirs)). It is not synced until you choose one."
            notices.append(LibrarySyncNotice(words: words, details: [], isProblem: false, answers: [.keepMine, .takeOther], question: one))
        }
        if pause == .otherRemote { notices.append(LibrarySyncNotice(words: Self.otherRemote, details: [], isProblem: true, answers: [.syncHere])) } else if pause != nil, let problem {
            notices.append(LibrarySyncNotice(words: problem, details: [], isProblem: true, answers: []))
        } else if let words = failures(names) {
            notices.append(LibrarySyncNotice(words: words, details: failed.count == 1 ? [] : failed.map { Self.quoted($0.template, names) + ": " + $0.message }, isProblem: true, answers: []))
        }
        return notices
    }
}
