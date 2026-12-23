import Foundation
import ImageFlowBook
import ImageFlowBookCore

/// What a book's template declares, read in the template's **default** format, whatever format the book chose.
///
/// The declarations (`TemplateInfo` of src/desktop.ts) name the format they are in, but not which one is the default. With those of the format the book chose, every
/// state of the book without a choice of its own, such as the one Undo returns to, would be judged by the wrong format, and
/// nothing would tell. So this type is all `SwiftBookRules` takes, and it is made only of an answer that says both.
///
/// **What the document service has to send**, as three fields of one reply:
/// - `readFor`: the text `"defaultFormat"`.
/// - `defaultFormatId`: which format that is, by the template and **not** copied from the declarations, or it checks nothing:
///   `!template.formats ? "default" : template.defaultFormat ?? Object.keys(template.formats)[0]`.
/// - `declarations`: `JSON.stringify(templateInfo(chooseFormat(template)))`, with no second argument for `chooseFormat`: for the
///   service, its template reader's `info` of the book with `project.format` removed. **As a text, not as an object**: the order of the layouts counts (the
///   first cover layout is the default one), and a decoded Swift dictionary has none.
///
/// `templates.info(book)` as the panels get it is in the book's chosen format, and is not this.
public struct DefaultFormatDeclarations: Sendable {
    /// What `readFor` has to be.
    public static let readFor = "defaultFormat"
    let template: Template

    /// Throws `notDefaultFormat` for declarations in another format than `defaultFormatID`, whatever `readFor` says.
    public init(readFor: String, defaultFormatID: String, declarations: String) throws {
        guard readFor == Self.readFor else { throw TemplateDeclarationsError.notDefaultFormat(readFor) }
        let template = try Template(json: Array(declarations.utf8))
        guard ExactString(template.formatID) == ExactString(defaultFormatID) else { throw TemplateDeclarationsError.notDefaultFormat(template.formatID) }
        self.template = template
    }
}

/// Where `SwiftBookRules` gets a template's declarations: in the app, the document service.
public protocol TemplateDeclarationsSource: Sendable {
    /// Reads the template in the folder of `book`. It is not called again before it has ended, so it has to end: with an error if the service does not
    /// answer. A `LocalizedError` is shown to the user with each edit that is refused for it.
    func defaultFormatDeclarations(for book: BookSnapshot) async throws -> DefaultFormatDeclarations
}

/// Why no edit can be judged. The descriptions are meant for the user.
public enum TemplateDeclarationsError: Error, Equatable, LocalizedError {
    /// The template was read in this format, or for this purpose, and not in its default format: a mistake of the service.
    case notDefaultFormat(String)
    /// Nobody has given the rules a template.
    case missing
    /// It is still being read.
    case late
    /// It cannot be read. `reason` is for the user, `detail` for the log.
    case unreadable(reason: String?, detail: String)

    static func reading(_ error: Error) -> TemplateDeclarationsError {
        if let error = error as? TemplateDeclarationsError { return error }
        return .unreadable(reason: (error as? LocalizedError)?.errorDescription, detail: String(describing: error))
    }

    public var errorDescription: String? {
        let cannot = "The template of this book cannot be read, so the book cannot be edited."
        switch self {
        case .notDefaultFormat, .missing: return cannot
        case .late: return "ImageFlow is still reading the template of this book. The book was not changed."
        case .unreadable(let reason, _): return cannot + (reason.map { " " + $0 } ?? "")
        }
    }
    public var recoverySuggestion: String? { self == .late ? "Try again in a moment." : nil }
    public var failureReason: String? {
        switch self {
        case .notDefaultFormat(let format): return "The declarations are for “\(format)” and not for the template's default format."
        case .missing: return "There are no declarations."
        case .late: return nil
        case .unreadable(_, let detail): return detail
        }
    }
}
