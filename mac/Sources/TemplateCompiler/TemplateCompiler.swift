import Foundation

/// Makes the module the sandboxed browser runs from a book's template (docs/decisions/0006-template-capabilities.md). It
/// reads the template's files and never runs them. How it does that is the implementation's business: on the Mac a child
/// process (`EsbuildTemplateCompiler`), on an iPad it could be a web view.
public protocol TemplateCompiler: Sendable {
    /// Throws `TemplateCompileError` for a fault of the template, `TemplateCompilerFailure` when the compiler itself did not
    /// come to an answer, and `CancellationError` when the task was cancelled.
    func compile(_ template: any TemplateFiles) async throws -> TemplateBundle
    /// Another one when the same template may come out differently: a cache keeps the bundles of each apart.
    var fingerprint: String { get }
}

/// What a compiled template consists of: the same as `bundleTemplate` in desktop/project.ts answers.
public struct TemplateBundle: Equatable, Sendable {
    /// By name: `template.js`, `template.js.map`, `template.css` if there are styles, and the pictures and fonts.
    public var files: [String: Data]
    /// The name in `files` of each file in the template's `assets/`, by its path in the template.
    public var urls: [String: String]
    /// What the pictures a template file draws depend on, by that file (desktop/picture-scopes.ts).
    public var pictureScopes: [String: String]
    public var warnings: [String]

    public init(files: [String: Data], urls: [String: String], pictureScopes: [String: String], warnings: [String]) {
        self.files = files
        self.urls = urls
        self.pictureScopes = pictureScopes
        self.warnings = warnings
    }
}

/// A fault of the template, for the person who edits it.
public struct TemplateCompileError: Error, Equatable, Sendable, LocalizedError {
    public struct Problem: Equatable, Sendable {
        public struct Location: Equatable, Sendable {
            /// From the book's folder, such as `template/index.tsx`.
            public var path: String
            /// Both count from 1.
            public var line, column: Int
            public init(path: String, line: Int, column: Int) { self.path = path; self.line = line; self.column = column }
        }
        public var message: String
        public var suggestion: String?
        public var location: Location?
        public init(message: String, suggestion: String? = nil, location: Location? = nil) {
            self.message = message
            self.suggestion = suggestion
            self.location = location
        }
    }
    public var message: String
    /// The first 50; the Book check lists each as a `template-compile-error`.
    public var problems: [Problem]
    public var errorDescription: String? { message }

    public init(message: String, problems: [Problem]) { self.message = message; self.problems = problems }
    /// One problem that is at no line of the template.
    init(_ message: String) { self.init(message: message, problems: [Problem(message: message)]) }
}

/// The compiler gave no answer. This says nothing about the template, and the next attempt starts afresh.
public enum TemplateCompilerFailure: Error, Equatable, Sendable, LocalizedError {
    /// It is not there, or not the version this app was made for.
    case unavailable(String)
    case timedOut(seconds: Double)
    case stopped

    public var errorDescription: String? {
        switch self {
        case .unavailable(let why): return "The template compiler could not be started. " + why
        case .timedOut(let seconds): return "The template was not compiled within \(seconds.formatted()) seconds."
        case .stopped: return "The template compiler stopped before it was done."
        }
    }
}
