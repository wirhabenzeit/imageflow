import Foundation
import ImageFlowBookCore

/// What the rules are asked to do to a book.
public struct BookEdit: Equatable, Sendable {
    public enum Change: Equatable, Sendable {
        /// One batch. What a page or an agent sent and is none has no typed form (`EditOperation.unread`), and the core refuses it.
        case operations([EditOperation])
        /// New contents for a text, by its id.
        case text(ExactString, contents: ExactString)
    }
    public let change: Change
    /// What Undo names it; nil for the words of the rules.
    public let label: String?
    public init(_ change: Change, label: String? = nil) { (self.change, self.label) = (change, label) }
}

/// What the rules need besides the book.
public struct RulesContext: Equatable, Sendable {
    /// What is known of the photos' originals, for `replace_source`: the size in pixels, upright, and the caption that the photo's own source gives it. nil for a photo says that its original cannot
    /// be read, and then its crop does not outlive a replacement. One that is not named is not known yet.
    public let originals: [ExactString: PhotoOriginal?]
    public init(originals: [ExactString: PhotoOriginal?] = [:]) { self.originals = originals }
}

/// What the rules say of a batch, carried out or only planned.
public struct EditReport: Equatable, Sendable {
    /// What each command did, and what was asked for that the book had already.
    public let messages: [String], unchanged: [String]
    /// In the order of the book.
    public let affectedSpreads: [String]
    public let affectsCover: Bool, reflow: Bool
    /// How many spreads only moved to other pages, in words.
    public let renumbered: String?
    /// The spreads that got a name in the batch, by that name.
    public let references: [(name: String, spread: String)]

    /// Without anything to say it is that of an edit that is no batch: a text, Undo and Redo.
    public init(messages: [String] = [], unchanged: [String] = [], affectedSpreads: [String] = []) {
        (self.messages, self.unchanged, self.affectedSpreads) = (messages, unchanged, affectedSpreads)
        (affectsCover, reflow, renumbered, references) = (false, false, nil, [])
    }
    public init(_ edit: LiveEdit) {
        (messages, unchanged, affectedSpreads) = (edit.messages, edit.unchanged, edit.affectedSpreads.map(\.text))
        (affectsCover, reflow, renumbered) = (edit.affectsCover, edit.reflow, edit.renumbered)
        references = edit.references.entries.compactMap { entry in entry.value.text.map { (entry.key.text, $0.text) } }
    }
    public static func == (a: EditReport, b: EditReport) -> Bool {
        a.messages == b.messages && a.unchanged == b.unchanged && a.affectedSpreads == b.affectedSpreads && a.affectsCover == b.affectsCover && a.reflow == b.reflow
            && a.renumbered == b.renumbered && a.references.elementsEqual(b.references) { $0 == $1 }
    }
}
