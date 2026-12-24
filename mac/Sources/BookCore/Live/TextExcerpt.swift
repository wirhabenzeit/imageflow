import Foundation

/// What a list shows of a Markdown text: its first heading or the title of its header, how it begins, and how many words it has (`excerpt` and `words` of
/// src/source-items.ts).
public struct TextExcerpt: Equatable, Sendable {
    public let heading: String?, body: String, words: Int

    /// `dialect`: what the text is written in besides Markdown; one that is not known counts as none.
    public init(_ text: String, dialect: String?) {
        let source = Markdown(text), body = String(decoding: source.body, as: UTF8.self), printed = dialect == "obsidian" ? Self.printedByObsidian(body) : body
        words = printed.unicodeScalars.split { jsSpaces.contains($0.value) }.filter { $0.contains { $0.properties.isAlphabetic || $0.properties.numericType != nil } }.count
        var lines = printed.split(whereSeparator: \.isNewline).map { trimmed(String($0)) }.filter { !$0.isEmpty }
        // The text's own heading when it starts with one. One further down names a later section.
        let leading = lines.first.flatMap { Self.replaced($0, #"^#{1,6}\s"#, "").utf8.count < $0.utf8.count ? Self.replaced($0, #"^#+\s*"#, "") : nil }
        let title = source.meta.record?.string("title").map(trimmed).flatMap { $0.isEmpty ? nil : $0 }
        heading = leading ?? title
        if leading != nil { lines.removeFirst() }
        // Enough lines for what is kept.
        var start = "", rest = lines[...]
        while start.utf16.count < 3 * Self.maximum, let line = rest.popFirst() {
            start += (start.isEmpty ? "" : " ") + Self.replaced(Self.replaced(line, #"^#{1,6}\s+"#, ""), #"^(?:>\s*)+"#, "")
        }
        start = Self.replaced(start, #"!?\[([^\]]*)\]\([^)]*\)"#, "$1")
        start = trimmed(Self.replaced(Self.replaced(start, #"[*_`#]|^[-+]\s"#, ""), #"\s+"#, " "))
        self.body = String(start.prefix(Self.maximum))
    }
    private static let maximum = 4096

    /// `printed` of src/dialects/obsidian.ts: a comment and an embed are gone, a link is its text, a highlight and a callout lose their marks.
    private static func printedByObsidian(_ body: String) -> String {
        var text = replaced(replaced(body, #"%%[\s\S]*?%%"#, " "), #"!\[\[[^\[\]\n]*\]\]"#, " ")
        let link = expression(#"\[\[([^\[\]\n|]*)(?:\|([^\[\]\n]*))?\]\]"#)
        for match in link.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let all = Range(match.range, in: text), let target = Range(match.range(at: 1), in: text) else { continue }
            text.replaceSubrange(all, with: linkText(String(text[target]), Range(match.range(at: 2), in: text).map { String(text[$0]) }))
        }
        return replaced(replaced(text, "==([^\\n]*?)==", "$1"), #"^(\s*>\s*)\[![^\]\s]+\][+-]?"#, "$1", .anchorsMatchLines)
    }
    /// `wikilinkText`
    private static func linkText(_ target: String, _ alias: String?) -> String {
        if let alias = alias.map(trimmed), !alias.isEmpty { return alias }
        let parts = target.split(separator: "#", omittingEmptySubsequences: false).map { trimmed(String($0)) }
        return ([parts[0]] + parts.dropFirst().filter { !$0.hasPrefix("^") }).filter { !$0.isEmpty }.joined(separator: " > ")
    }

    private static func expression(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: options) }
    private static func replaced(_ text: String, _ pattern: String, _ with: String, _ options: NSRegularExpression.Options = []) -> String {
        expression(pattern, options).stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: with)
    }
}
