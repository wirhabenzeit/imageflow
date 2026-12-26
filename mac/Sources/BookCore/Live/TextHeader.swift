import Foundation

/// The YAML header of a Markdown text as the editor and the Inspector list it, and the text below it (`splitFrontmatter` of src/frontmatter.ts, `metaText` of src/source-items.ts).
public struct TextHeader: Equatable, Sendable {
    public struct Field: Equatable, Sendable { public let name: String, value: String }
    public struct Problem: Equatable, Sendable {
        /// Of the file, the first being 1.
        public let line: Int
        public let message: String
        public var text: String { "Header, line \(line): \(message)" }
    }
    public let fields: [Field]
    /// The text begins with what is meant as a header and cannot be read as one.
    public let problem: Problem?
    /// Without the header, in plain Markdown as far as the syntax of the text is known.
    public let body: String
    public let words: Int, characters: Int

    /// `dialect`: what the text is written in besides Markdown.
    public init(_ text: String, dialect: String?) {
        let source = Markdown(text)
        fields = source.meta.record?.entries.map { Field(name: $0.key, value: Self.text($0.value)) } ?? []
        problem = source.meta.isInvalid ? Self.problem(in: source.lines.map { String(decoding: $0, as: UTF8.self) }) : nil
        let body = String(decoding: source.body, as: UTF8.self)
        self.body = TextExcerpt.printed(body, dialect: dialect)
        words = TextExcerpt(text, dialect: dialect).words
        characters = trimmed(body).count
    }

    /// The first line behind the longest beginning that is YAML. The reader does not say where it stopped.
    private static func problem(in lines: [String]) -> Problem {
        func reads(_ count: Int) -> Bool {
            switch YAMLReader.read(lines.prefix(count).joined(separator: "\n")) {
            case .malformed, .unreadable: return false
            case .unsupported, .value: return true
            }
        }
        // It reads as YAML, but as no list of fields.
        guard !reads(lines.count), lines.count <= 400 else { return Problem(line: 2, message: "The header must be a list of “key: value” fields.") }
        let good = (0..<lines.count).last { reads($0) } ?? 0
        return Problem(line: good + 2, message: "This cannot be read as YAML.")
    }
    private static func text(_ value: JSON) -> String {
        switch value {
        case .null: return "—"
        case .string(let text): return text
        case .array(let list): return list.items.map(text).joined(separator: ", ")
        case .object(let record):
            // Named places and similar records: their name, else their fields.
            return record.string("name") ?? record.entries.map { $0.key + ": " + text($0.value) }.joined(separator: ", ")
        default: return String(decoding: JSONText.compact(Value(value)), as: UTF8.self)
        }
    }
}
