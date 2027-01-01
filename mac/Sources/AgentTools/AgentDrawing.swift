import Foundation
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCore

/// A page of the render app that a check has drawn (src/render.tsx).
public struct CheckPage: Sendable {
    /// `check`, `cover-check`, `artwork` or `cover-artwork`.
    public let view: String
    /// What an image is to be taken of, and which elements are to be described, as JSON for the page's address.
    public let request: String?, inspect: String?
    /// Of the image: its longest edge in pixels.
    public let maxEdge: Int
    public let isJPEG: Bool
    public init(view: String, request: String? = nil, inspect: String? = nil, maxEdge: Int = 0, isJPEG: Bool = false) {
        (self.view, self.request, self.inspect, self.maxEdge, self.isJPEG) = (view, request, inspect, maxEdge, isJPEG)
    }
}

/// What became of it.
public struct CheckDrawing: Sendable {
    /// `report` and `preview` of the page (`RenderState`).
    public let status: Value, preview: Value?
    /// The image that was asked for, or why there is none.
    public let image: Data?, problem: String?
    public init(status: Value, preview: Value? = nil, image: Data? = nil, problem: String? = nil) { (self.status, self.preview, self.image, self.problem) = (status, preview, image, problem) }
}

/// The page did not get as far as saying what it drew.
public struct CheckDrawingFailure: Error, Equatable {
    /// `render-failed` or `render-timeout`.
    public let code: String, message: String
    public init(isTimeout: Bool = false, _ message: String) { (code, self.message) = (isTimeout ? "render-timeout" : "render-failed", message) }
}

/// One book, saved or not, for as many drawings as a check needs. All show it with the pictures and the template of the moment it was made.
public protocol DrawnBook: Sendable {
    /// How its photos, texts and files are (`sources` of its data), as JSON.
    var sources: Data { get }
    /// Of the compiled template.
    var sourceMap: Data? { get }
    /// Throws a `CheckDrawingFailure`, or a `CancellationError`.
    func draw(_ page: CheckPage) async throws -> CheckDrawing
    func end() async
}

/// What the type check says of the template.
public struct AgentTypes: Sendable {
    public let diagnostics: [AgentDiagnostic]
    /// How many problems there are in all.
    public let total: Int
    /// The files that were checked. Empty when the check could not be made, which is then the one diagnostic.
    public let files: [String]
    public init(_ diagnostics: [AgentDiagnostic], total: Int, files: [String]) { (self.diagnostics, self.total, self.files) = (diagnostics, total, files) }

    /// The check could not be made.
    public static func failed(_ code: String, _ message: String) -> AgentTypes {
        AgentTypes([AgentDiagnostic(code: code, stage: .template, severity: .error, message: message)], total: 1, files: [])
    }
    /// The files of the template the check looks at (`readSources` of desktop/typecheck-worker.ts). JSON is left out: it is only looked at where it is imported.
    /// `files`: others in it or beside them, by their path in the template.
    public static func sources(of book: BookSnapshot?, with files: some Sequence<String> = []) -> [String] {
        Set(book?.resources.keys.map { $0 } ?? []).union(files.map { "template/" + $0 }).filter { path in
            guard path.hasPrefix("template/"), !path.hasPrefix("template/vendor/"), !["template/types/imageflow.d.ts", "template/types/jsx-runtime.d.ts", "template/types/files.d.ts"].contains(path),
                  !path.split(separator: "/").contains(where: { ["node_modules", ".git", ".imageflow-sdk"].contains($0) }) else { return false }
            return ["ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs"].contains((path as NSString).pathExtension)
        }.sorted()
    }
}
