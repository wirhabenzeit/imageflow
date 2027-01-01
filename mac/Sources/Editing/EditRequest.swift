import Foundation
import ImageFlowBook
import ImageFlowBookCore

/// Names one request, so that sending it again does nothing twice. Whoever makes the request chooses it: a page or a panel that
/// had no answer in time repeats the request with the same one. For another edit it needs another id: a page that counts from 1 would use its
/// ids again after it was loaded anew.
public struct OperationID: Hashable, Sendable {
    public let text: String
    public init(_ text: String) { self.text = text }
    /// One that nobody has used.
    public init() { text = UUID().uuidString.lowercased() }
}

/// What a page is showing: a render of the book, in `/render/<id>`.
///
/// **Not a `BookRevision`.** That one names a state of the book and changes with each committed edit; edits and follows name it. The
/// service first draws a revision under the revision's own id, but draws it again under another one when a linked picture or a
/// preview arrives, which is no edit. So a render id says nothing about which book an edit was chosen against.
public struct RenderID: Hashable, Sendable {
    public let text: String
    /// nil for a text that the render routes do not take: they want 36 lower-case hexadecimal digits and hyphens.
    public init?(_ text: String) {
        guard text.utf8.count == 36, text.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) || $0 == 0x2D }) else { return nil }
        self.text = text
    }
}

/// An edit somebody asks for: a panel, a menu, the page.
public struct EditRequest: Equatable, Sendable {
    public enum Edit: Equatable, Sendable {
        /// One batch, which is carried out whole or not at all and is one step of Undo.
        case operations([EditOperation])
        /// The whole new Markdown of a text the book has in its folder, by the text's id; one step of Undo. It is no operation of `apply_book_changes`: those do not
        /// reach into texts, and Electron's editor writes the file itself.
        case text(ExactString, contents: ExactString)
        case undo, redo
    }
    /// What to do with an edit that was chosen against an older book than the one it meets. `EditQueue.commit` and the session decide by it.
    public enum StaleRule: Equatable, Sendable {
        /// Refuse it (`EditRefusal.stale`). The rule unless the sender says otherwise.
        case refuse
        /// Carry it out if all it changes is as the sender saw it, and refuse it otherwise. For what the user made on a page: an agent may have changed another sheet
        /// a moment ago, before the page shows it.
        case applyBeside
        /// Carry it out if it is valid in the book as it is now. Only for a command that names all it is about, so that it means the same in any book.
        case apply
        /// Carry it out if this is so in the book as it is now, and refuse it otherwise (`EditRefusal.changed`). For a command that names a place, and means
        /// what the sender saw there.
        case applyIf(Expectation)
        /// Carry it out if the book has no spread by then, and refuse it otherwise: for what starts an empty book, which asked twice would start it twice.
        case applyIfEmpty
    }
    /// What a place in the book has to hold.
    public struct Expectation: Equatable, Sendable {
        /// The spread, or the cover (`coverID`), and which of its pages if it is shown as two.
        public let sheet: ExactString, page: PageSide?
        /// The layout there: what a box or a parameter is, is a matter of the layout.
        public let layout: ExactString
        /// One of its boxes with the photo or text in it, nil for an empty one.
        public let box: Box?
        public struct Box: Equatable, Sendable {
            let id: ExactString, kind: ExactString, source: ExactString?
            public init(_ id: ExactString, photo: ExactString?) { (self.id, kind, source) = (id, "photo", photo) }
            public init(_ id: ExactString, text: ExactString?) { (self.id, kind, source) = (id, "text", text) }
        }
        /// Values the edit replaces: one who typed over a value means the one that was shown.
        public let values: [Held]
        public enum Held: Equatable, Sendable {
            /// A parameter of this sheet and page, or of the document, as the template marks it (`ParameterAddress.init(path:)`), and its value if it has one.
            case parameter(String, Value?)
            /// One of the texts the book saves for a photo (`set_photo_metadata`).
            case photo(ExactString, field: ExactString, Value?)
        }
        public init(sheet: ExactString, page: PageSide? = nil, layout: ExactString, box: Box? = nil, values: [Held] = []) {
            (self.sheet, self.page, self.layout, self.box, self.values) = (sheet, page, layout, box, values)
        }
        /// That the box is as the list of what is set aside showed it.
        public init(_ target: KeptContent.Target, of sheet: ExactString) {
            self.init(sheet: sheet, page: target.page, layout: target.layout, box: target.isPhoto ? Box(target.box, photo: target.holds) : Box(target.box, text: target.holds))
        }
        func isMet(in book: LiveBook) -> Bool {
            guard let sheet = book.sheet(sheet), sheet.isSplit == (page != nil), let state = sheet.state(page), state["definition"]?.text == layout else { return false }
            if let box, state["boxes"]?.record?[box.id]?.record?[box.kind]?.text != box.source { return false }
            return values.allSatisfy { held in
                switch held {
                case .parameter(let path, let value):
                    guard let address = ParameterAddress(path: path, sheet: self.sheet, page: page) else { return false }
                    return book.value(at: address) == value
                case .photo(let id, let field, let value): return book.photos[id].map { $0[field] == value } ?? false
                }
            }
        }
    }

    public let operationID: OperationID
    /// The book the sender saw.
    public let basedOn: BookRevision
    public let edit: Edit
    /// What Undo calls it; nil for the words of the rules. Of no use for Undo and Redo themselves.
    public let label: String?
    public let ifStale: StaleRule
    /// What the rules have to know besides the book: `RulesContext(originals:)` for `replace_source`.
    public let context: RulesContext

    public init(operationID: OperationID = OperationID(), basedOn: BookRevision, edit: Edit, label: String? = nil, ifStale: StaleRule = .refuse,
                context: RulesContext = RulesContext()) {
        (self.operationID, self.basedOn, self.edit) = (operationID, basedOn, edit)
        (self.label, self.ifStale, self.context) = (label, ifStale, context)
    }
}

extension EditRequest {
    /// The form the rules take.
    static func commands(_ operations: [EditOperation], label: String?) -> BookEdit { BookEdit(.operations(operations.map(\.record)), label: label) }
    static func text(_ id: ExactString, contents: ExactString, label: String?) -> BookEdit { BookEdit(.text(id, contents: contents), label: label) }
}
