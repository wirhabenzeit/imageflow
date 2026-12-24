import Foundation

/// `canonicalJson` of src/canonical-json.ts: the same bytes for equal values, whatever the order of their keys. Snapshots
/// are stored as these bytes and named by their digest, and revisions are hashes of them.
public enum CanonicalJSON {
    /// JSON has no infinity, but `1e400` reads as one.
    public struct NotFinite: Error, Equatable, LocalizedError {
        public var errorDescription: String? { "Cannot serialize a non-finite number." }
    }

    public static func bytes(_ value: JSON) throws -> [UInt8] {
        var out: [UInt8] = []
        try write(value, to: &out)
        return out
    }

    private static func write(_ value: JSON, to out: inout [UInt8]) throws {
        switch value {
        case .null: out.append(contentsOf: "null".utf8)
        case .bool(let flag): out.append(contentsOf: (flag ? "true" : "false").utf8)
        case .number(let number):
            guard number.isFinite else { throw NotFinite() }
            out.append(contentsOf: JSONText.number(number).utf8)
        case .string(let text): JSONText.writeText(text, to: &out)
        case .array(let array):
            out.append(UInt8(ascii: "["))
            for (n, item) in array.items.enumerated() {
                if n > 0 { out.append(UInt8(ascii: ",")) }
                try write(item, to: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .object(let object):
            out.append(UInt8(ascii: "{"))
            // By UTF-16 units, as `Array.prototype.sort` does: an emoji before U+E000 and what follows, unlike its bytes.
            for (n, entry) in object.entries.sorted(by: { precedes($0.key, $1.key) }).enumerated() {
                if n > 0 { out.append(UInt8(ascii: ",")) }
                JSONText.writeText(entry.key, to: &out)
                out.append(UInt8(ascii: ":"))
                try write(entry.value, to: &out)
            }
            out.append(UInt8(ascii: "}"))
        }
    }
}
