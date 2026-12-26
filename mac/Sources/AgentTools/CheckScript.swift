import Foundation
import ImageFlowBookCore
import JavaScriptCore

/// The code of the Electron app that says what a check draws, and what it found (mac/service/agent-checks.ts), so that agents are told the same by both. It has an engine
/// of its own, with nothing in it besides: no template code runs there. One for each check, since it remembers how far that is.
public final class CheckScript: @unchecked Sendable {
    private let queue = DispatchQueue(label: "imageflow.check-script", qos: .userInitiated)
    /// Only on `queue`.
    private var context: JSContext?
    private let file: URL

    /// `file`: agent-checks.js in the resources of the app.
    public init(_ file: URL) { self.file = file }

    /// `given` and the answer are JSON.
    func call(_ name: String, _ given: Data) async throws -> Value {
        let answer: Data = try await withCheckedThrowingContinuation { done in
            queue.async { [self] in done.resume(with: Result { try answered(name, given) }) }
        }
        return Value(try JSONParser.parse(answer))
    }
    private func answered(_ name: String, _ given: Data) throws -> Data {
        let context = try loaded()
        let answer = context.objectForKeyedSubscript("imageflowChecks").call(withArguments: [name, String(decoding: given, as: UTF8.self)])
        if let exception = context.exception {
            context.exception = nil
            throw AgentFailure("AUTHORING_FAILED", exception.toString())
        }
        return Data((answer?.toString() ?? "null").utf8)
    }
    private func loaded() throws -> JSContext {
        if let context { return context }
        guard let source = try? String(contentsOf: file, encoding: .utf8), let context = JSContext() else { throw AgentFailure("AUTHORING_FAILED", "This copy of ImageFlow lacks what it checks books with.") }
        context.exceptionHandler = { $0?.exception = $1 }
        context.evaluateScript(source)
        if let exception = context.exception { throw AgentFailure("AUTHORING_FAILED", exception.toString()) }
        self.context = context
        return context
    }

    // MARK: The words of an export (src/export-errors.ts)

    /// What the question before an export lists; `errors` are findings as the page gives them, as JSON.
    public func exportErrors(_ errors: Data) async throws -> String { try await call("exportErrors", errors).text?.text ?? "" }
    /// What is said of one that was saved.
    public func exportFound(errors: Data, warnings: Data, isProof: Bool) async throws -> String {
        try await call("exportFound", JSONPieces([("errors", errors), ("warnings", warnings), ("kind", Data((isProof ? "\"proof\"" : "\"print\"").utf8))]).data).text?.text ?? ""
    }
    /// The Book check it leaves, as `window.imageflowCheckReport()` has its `diagnostics` and `panel`. `book`: what was drawn, as the page takes it.
    public func exportCheck(errors: Data, warnings: Data, book: Data) async throws -> (diagnostics: Data, panel: Data) {
        let answer = try await call("exportCheck", JSONPieces([("errors", errors), ("warnings", warnings), ("book", book)]).data).record ?? Record()
        guard let diagnostics = answer["diagnostics"], let panel = answer["panel"] else { throw AgentFailure("AUTHORING_FAILED", "What the export found could not be read.") }
        return (diagnostics.data, panel.data)
    }
}

/// A JSON object made of parts that are JSON already, some of them megabytes long.
struct JSONPieces {
    private(set) var data = Data("{".utf8)
    /// Those without a value are left out.
    init(_ pieces: [(String, Data?)]) {
        for case (let name, let piece?) in pieces {
            if data.count > 1 { data.append(UInt8(ascii: ",")) }
            data.append(contentsOf: JSONText.compact(.text(ExactString(name))))
            data.append(UInt8(ascii: ":"))
            data.append(piece)
        }
        data.append(UInt8(ascii: "}"))
    }
}
extension Value { var data: Data { Data(JSONText.compact(self)) } }
