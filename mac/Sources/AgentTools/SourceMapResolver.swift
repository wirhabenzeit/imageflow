import Foundation
import ImageFlowBookCore

/// Where a stack names a line of the template, by the source map of its bundle (desktop/source-location.ts, whose `SourceMap` is Node's).
struct SourceMapResolver {
    struct Place: Equatable {
        /// From the book's folder, such as `template/index.tsx`; line and column count from 1.
        let path: String, line: Int, column: Int
        var location: Record { Record(["path": .string(path), "line": .count(line), "column": .count(column)]) }
    }
    /// The start of a piece of a generated line, and where it comes from; all count from 0.
    struct Segment: Equatable { let column: Int, source: Int, originalLine: Int, originalColumn: Int }

    private let sources: [String?]
    /// By generated line.
    let lines: [[Segment]]

    /// `map`: the JSON of a source map, version 3. Nil for one that cannot be read.
    init?(_ map: Data) {
        guard let map = try? JSONParser.parse(map).object, let sources = map.array("sources")?.items, let mappings = map.string("mappings") else { return nil }
        self.sources = sources.map(\.string)
        lines = Self.lines(of: mappings)
    }

    static func lines(of mappings: String) -> [[Segment]] {
        // All but the generated column go on from the line before.
        var source = 0, line = 0, column = 0
        return mappings.utf8.split(separator: UInt8(ascii: ";"), omittingEmptySubsequences: false).map { text in
            var generated = 0
            return text.split(separator: UInt8(ascii: ",")).compactMap { part in
                let values = numbers(in: part)
                guard let first = values.first else { return nil }
                generated &+= first
                // One without a source is code of the bundler.
                guard values.count >= 4 else { return nil }
                source &+= values[1]
                line &+= values[2]
                column &+= values[3]
                return Segment(column: generated, source: source, originalLine: line, originalColumn: column)
            }
        }
    }
    private static let digits: [UInt8: Int] = Dictionary(uniqueKeysWithValues: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8.enumerated().map { ($1, $0) })
    /// Base64 VLQ: five bits in each digit, the lowest first, a sixth that says that more follow, and the sign in the lowest bit of the number. What is no number ends the list.
    static func numbers(in text: some Sequence<UInt8>) -> [Int] {
        var numbers: [Int] = [], value = 0, shift = 0
        for byte in text {
            guard let digit = digits[byte], shift < 60 else { return numbers }
            value |= (digit & 31) << shift
            if digit & 32 != 0 { shift += 5; continue }
            numbers.append(value & 1 == 1 ? -(value >> 1) : value >> 1)
            (value, shift) = (0, 0)
        }
        return numbers
    }

    /// The first frame of `stack` in the template's bundle that comes from a file of the template.
    func place(in stack: String?) -> Place? {
        guard let stack else { return nil }
        for frame in stack.matches(of: #/\/template\/template\.js:([0-9]+):([0-9]+)/#) {
            guard let line = Int(frame.output.1), let column = Int(frame.output.2), lines.indices.contains(line - 1),
                  let segment = lines[line - 1].last(where: { $0.column <= column - 1 }), sources.indices.contains(segment.source), let source = sources[segment.source],
                  let path = Self.path(of: source) else { continue }
            return Place(path: path, line: segment.originalLine + 1, column: segment.originalColumn + 1)
        }
        return nil
    }
    /// A source is named from the bundle, which lies in `template/`. Nil for one outside of it, such as a module of the app.
    private static func path(of source: String) -> String? {
        let source = source.starts(withBytesOf: "file://") ? String(decoding: source.utf8.dropFirst(7), as: UTF8.self) : source
        guard !source.isEmpty, !source.utf8.contains(UInt8(ascii: ":")), source.utf8.first != UInt8(ascii: "/") else { return nil }
        var parts = ["template"]
        for part in source.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map({ String(decoding: $0, as: UTF8.self) }) {
            if part == ".." { _ = parts.popLast() } else if part != "." { parts.append(part) }
        }
        return parts.first == "template" && parts.count > 1 ? parts.joined(separator: "/") : nil
    }
}
