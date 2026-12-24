import Foundation
import ImageFlowBookCore

/// A tool's result as an MCP client gets it: its fields as text and as structured content, a picture as content of its own and not among the fields, and
/// `isError` exactly when the call failed, which `error: { code, message }` says. A check that found problems in the book is a successful call.
public struct ToolReply: Equatable, Sendable {
    public let text: String
    public let structured: Record
    public let image: Image?
    public let isError: Bool
    public struct Image: Equatable, Sendable { public let base64: String, mimeType: String }

    public init(_ result: Record, limits: AgentLimits = AgentLimits()) {
        let whole = ToolReply(whole: result)
        guard whole.size > limits.responseBytes - 1024 else { self = whole; return }
        self.init(LinkError("PAYLOAD_TOO_LARGE", "The ImageFlow result exceeds 8 MiB. Request fewer results, fewer source files, or a smaller image."))
    }
    public init(_ error: any Error) {
        let failure = error as? LinkError ?? LinkError("BRIDGE_ERROR", (error as? LocalizedError)?.errorDescription ?? "The ImageFlow request failed.")
        self.init(whole: Record([("state", LinkText.text("error")), ("error", LinkText.error(failure))]))
    }

    private init(whole result: Record) {
        var fields = result, picture: Image?
        if let image = result["image"]?.record, let data = image["data"]?.text, let type = image["mimeType"]?.text, type == "image/png" || type == "image/jpeg" {
            picture = Image(base64: data.text, mimeType: type.text)
            fields.set("image", .record(image.removing(["data"])))
        }
        let failure = result["error"]?.record
        // An app from a beta has codes in another casing.
        if var failure, let code = failure["code"]?.text {
            failure.set("code", LinkText.text(Self.code(code.text)))
            fields.set("error", .record(failure))
        }
        text = String(decoding: JSONText.compact(.record(fields)), as: UTF8.self)
        (structured, image, isError) = (fields, picture, failure != nil)
    }
    /// The bytes of the reply, near enough: the fields come twice, once as a text within JSON.
    private var size: Int {
        let quoted = JSONText.compact(LinkText.text(text)).count
        return quoted + text.utf8.count + (image?.base64.utf8.count ?? 0) + 128
    }

    /// `mcpErrorCode`
    static func code(_ code: String) -> String {
        let words = code.uppercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        let normal = words.joined(separator: "_")
        return normal == "REQUEST_CANCELLED" ? "CANCELLED" : normal
    }
}
