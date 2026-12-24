import Foundation

/// Checks the types of a book's template for the Book check. It reads the template's files and never runs them. On the Mac a child process does it
/// (`NativeTypeChecker`); on an iPad it could be the JavaScript TypeScript in a web view.
public protocol TemplateTypeChecker: Sendable {
    /// Throws `TemplateTypeCheckFailure` when there is no answer, and `CancellationError` when the task was cancelled.
    func check(_ template: any TemplateFiles) async throws -> TemplateTypeReport
    /// Another one when the same template may be judged differently. It may read files.
    var fingerprint: String { get }
}

/// What the compiler has to say of a template.
public struct TemplateTypeReport: Codable, Equatable, Sendable {
    public struct Problem: Codable, Equatable, Sendable {
        /// TypeScript's number for it: 2322 is a value of the wrong type.
        public var code: Int
        public var message: String
        /// From the book's folder, such as `template/index.tsx`. Nil for a problem that is in no file.
        public var path: String?
        /// Both count from 1, a column in UTF-16 units.
        public var line, column: Int?

        public init(code: Int, message: String, path: String? = nil, line: Int? = nil, column: Int? = nil) {
            (self.code, self.message, self.path, self.line, self.column) = (code, message, path, line, column)
        }
    }
    /// The first `limit`, by file and place.
    public var problems: [Problem]
    /// How many there are in all.
    public var total: Int
    public static let limit = 50

    public init(problems: [Problem], total: Int? = nil) { (self.problems, self.total) = (problems, total ?? problems.count) }
}

/// Why there is no report. The words are those of desktop/typecheck.ts and its worker.
public enum TemplateTypeCheckFailure: Error, Equatable, Sendable, LocalizedError {
    /// The checker is not in this app, or cannot be started.
    case unavailable(String)
    /// The template is not one to check: too large, or with a link that leads out of it.
    case refused(String)
    case timedOut(seconds: Double)
    case outOfMemory
    case stopped

    /// What the Book check calls it.
    public var code: String {
        switch self {
        case .timedOut: return "typescript-timeout"
        case .outOfMemory: return "typescript-out-of-memory"
        case .unavailable, .refused, .stopped: return "typescript-unavailable"
        }
    }
    public var errorDescription: String? {
        switch self {
        case .unavailable(let why): return "The template type checker could not be started. " + why
        case .refused(let why): return why
        case .timedOut(let seconds): return "Type checking exceeded \(seconds.formatted()) seconds. Reduce template complexity and try again."
        case .outOfMemory: return "Type checking ran out of memory. The template’s declarations, including vendored packages, are too large to check."
        case .stopped: return "The template type checker stopped without a result."
        }
    }
}
