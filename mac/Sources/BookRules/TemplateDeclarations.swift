import Foundation
import ImageFlowBook
import ImageFlowBookCore

/// What a book's template declares, read in the template's **default** format, whatever format the book chose.
///
/// The declarations (`TemplateInfo` of src/desktop.ts) name the format they are in, but not which one is the default. With those of the format the book chose, every
/// state of the book without a choice of its own, such as the one Undo returns to, would be judged by the wrong format, and
/// nothing would tell. So this type is all `SwiftBookRules` takes, and it is made only of an answer that says both.
public struct DefaultFormatDeclarations: Sendable {
    public let template: Template

    /// Reads what a page answered that ran the template (`DeclarationsPage.script`), which code of the template's author can have written:
    /// - `{ "info", "defaultFormatId" }`: the declarations, and which format is the default one by the template itself, **not** copied from the declarations, or it checks nothing.
    ///   Declarations in another format throw `notDefaultFormat`.
    /// - `{ "error", "issues" }`: why it did not load, thrown as a `TemplateDeclarationFault`, as are declarations that are not of the right form.
    public init(reported answer: [UInt8]) throws {
        let reply: JObject
        do {
            guard let object = try JSONParser.parse(answer).object else { throw TemplateDeclarationFault.unloaded }
            reply = object
        } catch let error as JSONError { throw TemplateDeclarationFault(message: error.localizedDescription) }
        if let error = reply.string("error") { throw TemplateDeclarationFault(error, issues: reply.array("issues")?.items ?? []) }
        guard let info = reply["info"], let defaultFormatID = reply.string("defaultFormatId") else { throw TemplateDeclarationFault.unloaded }
        let template: Template
        do { template = try Template(reported: info) } catch let error as TemplateError {
            throw TemplateDeclarationFault(message: error.localizedDescription, issues: [.init(path: error.path.joined(separator: "."), message: error.problem)])
        }
        try self.init(template, defaultFormatID: defaultFormatID)
    }
    init(_ template: Template, defaultFormatID: String) throws {
        guard ExactString(template.formatID) == ExactString(defaultFormatID) else { throw TemplateDeclarationsError.notDefaultFormat(template.formatID) }
        self.template = template
    }
}

/// The template is at fault: it does not load, or declares what it may not. The text is for the person who edits it.
public struct TemplateDeclarationFault: Error, Equatable, LocalizedError {
    public struct Issue: Equatable, Sendable {
        /// Where in the declarations, such as `spreads.story.label`; empty for all of them.
        public let path: String
        public let message: String
        public init(path: String, message: String) { (self.path, self.message) = (path, message) }
    }
    public let message: String
    /// Each thing that is wrong with the declarations; none for a template that did not load for another reason.
    public let issues: [Issue]
    public var errorDescription: String? { message }

    public init(message: String, issues: [Issue] = []) { (self.message, self.issues) = (message, issues) }
    static let unloaded = TemplateDeclarationFault(message: "The template did not load.")

    /// The page words both, as long as it likes.
    fileprivate init(_ error: String, issues: [JSON]) {
        let words = { (text: String) in String(text.prefix(2000)) }
        self.issues = issues.prefix(50).compactMap { item in
            guard let issue = item.object, let path = issue.string("path"), let message = issue.string("message") else { return nil }
            return Issue(path: words(path), message: words(message))
        }
        // A template this app cannot run says what is wrong without saying where.
        guard let first = self.issues.first, !first.path.isEmpty, first.message == words(error) else { message = words(error); return }
        message = (["Template"] + first.path.components(separatedBy: ".")).joined(separator: " → ") + ": " + first.message
    }
}

/// Where `SwiftBookRules` gets a template's declarations: in the app, a page that runs it (`TemplatePages`).
public protocol TemplateDeclarationsSource: Sendable {
    /// Reads the template in the folder of `book`. It is not called again before it has ended, so it has to end: with an error if the
    /// template does not. A `LocalizedError` is shown to the user with each edit that is refused for it.
    func defaultFormatDeclarations(for book: BookSnapshot) async throws -> DefaultFormatDeclarations
}

/// Why no edit can be judged. The descriptions are meant for the user.
public enum TemplateDeclarationsError: Error, Equatable, LocalizedError {
    /// The template was read in this format, and not in its default format: a mistake of whoever read it.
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
