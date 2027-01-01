import Foundation
import ImageFlowBookCore

/// Something the app asks of a page that draws a book (src/render-protocol.ts): a call of `window.imageflowRender`, which is evaluated in the page, as it has no channel to the app.
public protocol RenderAsk: Codable, Equatable, Sendable {
    associatedtype Reply: Codable & Equatable & Sendable
    static var operation: String { get }
}

extension RenderAsk {
    /// The call, whose answer is for `reply`. The document is there before its program is: after `programMs` without one the page answers that it has none.
    public func script(programMs: Int) throws -> String {
        """
        (async () => {
          for (const until = Date.now() + \(programMs); !window.imageflowRender; await new Promise((next) => setTimeout(next, 10))) if (Date.now() >= until) return 'null';
          return JSON.stringify(await window.imageflowRender.\(Self.operation)(\(try Value(encoding: self).jsonText)));
        })()
        """
    }
    /// What the page answered; nil when its program does not run yet. Half a character, which JavaScript allows in a text, is replaced. Not for the main thread where the answer can be large.
    public static func reply(_ text: String) throws -> Reply? {
        let value = try Value(parsing: [UInt8](text.utf8), replacingHalfCharacters: true)
        return value == .null ? nil : try value.decoded()
    }
}
