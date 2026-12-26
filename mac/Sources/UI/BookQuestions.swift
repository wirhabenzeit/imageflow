import Foundation
import ImageFlowBook
import ImageFlowLibrary
import ImageFlowSyncSetup

/// What the user is asked about a book or a template, beside its sync. The last button changes nothing.
extension SyncQuestion {
    /// Another program changed the book beside unsaved edits, or left it unreadable. The buttons are `VersionAnswer`'s.
    public static func versions(_ name: String, _ change: OutsideChange) -> SyncQuestion {
        guard let problem = change.problem else {
            return SyncQuestion(message: "“\(name)” was changed by another program, and you have changes that are not saved.",
                                detail: "Which version do you want to keep? If you use the one on the disk, Undo brings yours back. Changed on the disk: " + listed(change.paths) + ".", buttons: VersionAnswer.all.map(\.rawValue))
        }
        return SyncQuestion(message: "Another program changed “\(name)”, and it cannot be read now.",
                            detail: problem.localizedDescription + " ImageFlow still has the book as you saw it last. If you keep that, it is written over what is on the disk.", buttons: VersionAnswer.unreadable.map(\.rawValue))
    }
    public enum VersionAnswer: String, Sendable {
        case mine = "Keep My Version", outside = "Use Version on Disk", later = "Decide Later"
        static let all: [VersionAnswer] = [.mine, .outside, .later], unreadable: [VersionAnswer] = [.mine, .later]
        public init(_ button: Int, of change: OutsideChange) {
            let answers = change.problem == nil ? Self.all : Self.unreadable
            self = answers.indices.contains(button) ? answers[button] : .later
        }
    }
    private static func listed(_ paths: [String]) -> String { paths.prefix(3).joined(separator: ", ") + (paths.count > 3 ? " and \(paths.count - 3) more" : "") }

    public static let revertToOpened = SyncQuestion(message: "Restore the opening content and settings?", detail: "The book goes back to what it was when you opened it. Photos that were added since stay in its list. Undo brings your changes back.", buttons: ["Restore", "Cancel"])

    public static let notTrusted = SyncQuestion(message: "This book is not trusted.", detail: "Its template asks before it connects to the internet.", buttons: ["OK"])
    public static func stopTrusting(syncs: Bool) -> SyncQuestion {
        SyncQuestion(message: "Stop trusting this book’s template?", detail: "Maps and other pictures that load from the internet stop drawing until you trust the book again."
                        + (syncs ? " The book also stops syncing on this Mac; other Macs keep syncing it." : ""), buttons: ["Stop Trusting", "Cancel"], destructive: 0)
    }

    // MARK: Closing and quitting

    public static func exporting(_ name: String, quits: Bool) -> SyncQuestion {
        SyncQuestion(message: "“\(name)” is still being exported.", detail: (quits ? "Quitting" : "Closing the book") + " cancels the export.", buttons: [quits ? "Cancel Export and Quit" : "Cancel Export and Close", "Keep Exporting"])
    }
    /// `left`: how many originals of each book have still to go.
    public static func uploading(_ left: [(name: String, count: Int)]) -> SyncQuestion {
        SyncQuestion(message: "Originals are still uploading.", detail: left.map { "“\($0.name)”: " + ($0.count == 1 ? "1 original" : "\($0.count) originals") }.joined(separator: "\n") + "\n\nThe rest is uploaded when ImageFlow is open again. Until then other Macs show previews of these photos.",
                     buttons: ["Quit", "Keep Uploading"])
    }
    public static func downloading(_ count: Int) -> SyncQuestion {
        SyncQuestion(message: count == 1 ? "A book is still downloading." : "\(count) books are still downloading.", detail: "Quitting cancels the download. What has arrived is used when you download the book again.", buttons: ["Quit", "Keep Downloading"])
    }

    // MARK: Templates

    /// Before an import takes the place of a template that is there; nil where that needs no question.
    public static func replacing(_ asked: TemplateImport) -> SyncQuestion? {
        guard let current = asked.current else { return nil }
        if !current.isBuiltIn, current.unavailable != nil {
            return SyncQuestion(message: "Replace \(current.label) with version \(asked.template.version)?", detail: "The one in the library cannot be loaded at the moment, so it may be a later version.", buttons: ["Replace", "Cancel"], destructive: 0)
        }
        switch asked.kind {
        case .older: return SyncQuestion(message: "Replace \(current.label) \(current.version) with the older version \(asked.template.version)?", detail: "", buttons: ["Replace", "Cancel"], destructive: 0)
        case .changed: return SyncQuestion(message: "Replace \(current.label) \(current.version) with a different template of the same version?", detail: "Use a new version number for a changed template.", buttons: ["Replace", "Cancel"], destructive: 0)
        case .new, .newer, .same: return nil
        }
    }
    public static func importing(_ template: LibraryTemplate) -> SyncQuestion {
        var detail: [String] = []
        if !template.packages.isEmpty { detail.append("It includes these npm packages, bundled into the template:\n" + template.packages.map { "• \($0.name) \($0.version)" + ($0.license.isEmpty ? "" : " (\($0.license))") }.joined(separator: "\n")) }
        if !template.network.isEmpty {
            detail.append("To draw its pages and editors, while you edit and when you export, it connects to:\n" + template.network.map { "• " + $0 }.joined(separator: "\n")
                + "\nIt can send what you edit there. Exporting books made from it needs these sites.")
        }
        detail.append("Templates contain code: only import templates from people you trust.")
        return SyncQuestion(message: ["Import", template.label, template.version].filter { !$0.isEmpty }.joined(separator: " ") + "?", detail: detail.joined(separator: "\n\n"), buttons: ["Import", "Cancel"])
    }
    public static let allowSites = "Allow these sites in every book made from this version"
    public static func removing(_ template: LibraryTemplate) -> SyncQuestion {
        SyncQuestion(message: "Move \(template.label) to the Trash?", detail: "Books made from it keep their own copy." + (template.replacesBuiltIn ? " The built-in template will be restored." : ""), buttons: ["Move to Trash", "Cancel"])
    }
}
