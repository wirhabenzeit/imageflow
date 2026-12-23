import Foundation
import ImageFlowBook
import ImageFlowBookCore

/// What a book's template declares, read in the template's **default** format, whatever format the book chose.
///
/// The declarations (`TemplateInfo` of src/desktop.ts) do not say which kind they are. With those of the format the book chose, every
/// state of the book without a choice of its own, such as the one Undo returns to, would be judged by the wrong format, and
/// nothing would tell. So this type is all `SwiftBookRules` takes, and it is made only of an answer that says what it was read for.
///
/// **What the document service has to send**, as two fields of one reply:
/// - `readFor`: the text `"defaultFormat"`.
/// - `declarations`: `JSON.stringify(templateInfo(chooseFormat(template)))`, with no second argument for `chooseFormat`: for the
///   service, its template reader's `info` of the book with `project.format` removed. **As a text, not as an object**: the order of the layouts counts (the
///   first cover layout is the default one), and a decoded Swift dictionary has none.
///
/// `templates.info(book)` as the panels get it is in the book's chosen format, and is not this.
public struct DefaultFormatDeclarations: Sendable {
    /// What `readFor` has to be.
    public static let readFor = "defaultFormat"
    let template: Template

    public init(readFor: String, declarations: String) throws {
        guard readFor == Self.readFor else { throw TemplateDeclarationsError.notDefaultFormat(readFor) }
        template = try Template(json: Array(declarations.utf8))
    }
}

/// Where `SwiftBookRules` gets a template's declarations: in the app, the document service.
public protocol TemplateDeclarationsSource: Sendable {
    /// Reads the template in the folder of `book`.
    func defaultFormatDeclarations(for book: BookSnapshot) async throws -> DefaultFormatDeclarations
}

public enum TemplateDeclarationsError: Error, Equatable, LocalizedError {
    case notDefaultFormat(String)
    /// There are none yet.
    case missing

    public var errorDescription: String? {
        switch self {
        case .notDefaultFormat(let readFor): return "The template was read for “\(readFor)” and not in its default format."
        case .missing: return "The template of this book has not been read yet."
        }
    }
}
