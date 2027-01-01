import Foundation
import ImageFlowBookCore
import ImageFlowPageChannel

/// Book check's rows: one for each problem of the book, with every place it occurs at.
struct CheckRow {
    let key: String, level: BookCheckRow.Level, text: CheckText
    var items: [Issue]
    var note: AwayNote?

    /// Errors come first, then those that only print has a problem with (an original a preview stands in for), then warnings, then notes.
    static func all(_ errors: [Issue], _ warnings: [Issue]) -> [CheckRow] {
        let found = AwayNote.take(from: errors, warnings)
        var rows: [CheckRow] = [], places: [ExactString: Int] = [:]
        for (level, issues) in [(BookCheckRow.Level.error, found.errors), (.warning, found.warnings)] {
            for issue in issues {
                let (key, text) = CheckText.of(issue), id = level.rawValue + " " + key
                if let place = places[ExactString(id)] { rows[place].items.append(issue) } else {
                    places[ExactString(id)] = rows.count
                    rows.append(CheckRow(key: id, level: level, text: text, items: [issue]))
                }
            }
        }
        func rank(_ row: CheckRow) -> Int { row.level == .warning ? 2 : row.key.starts(withBytesOf: "error source-unavailable") ? 1 : 0 }
        return (0...2).flatMap { wanted in rows.filter { rank($0) == wanted } }
            + found.notes.map { CheckRow(key: "info " + $0.reason.rawValue, level: .info, text: CheckText($0.text), items: $0.placed, note: $0) }
    }

    /// The messages of a row that has no words of its own, each once.
    func messages(_ readable: (Issue) -> String) -> [String] {
        if level == .info || text.detail != nil { return [] }
        return items.map { issue in ExactString(issue.fields.truthy("problem").map { Value.written($0).withStop } ?? readable(issue)) }.unique
            .filter { ExactString($0.text.withoutStop) != ExactString(text.title) }.map(\.text)
    }

    /// What tells one place of a problem from the others, from the finding's values: "170 ppi, needs 180". Without any, its own message, unless the row says
    /// it once for all of them. `messages`: those of the row.
    func place(of issue: Issue, _ messages: [String], _ readable: (Issue) -> String) -> String? {
        let details = issue.details
        func written(_ key: ExactString) -> String { Value.written(details[key]) }
        switch issue.code {
        case "photo-resolution-low" where details["ppi"] != nil: return written("ppi") + " ppi, needs " + written("minimumPpi")
        case "photo-set-below-min" where details["min"] != nil: return written("count") + " of " + written("min") + " photos"
        case "photo-set-over-max" where details["max"] != nil: return written("count") + " photos, shows " + written("max")
        case "text-overflow" where details.truthy("overflowCharacters") != nil: return written("overflowCharacters") + " characters left over"
        case "text-too-small" where details["sizePt"] != nil: return written("sizePt") + " pt, needs " + written("minimumPt")
        case "text-outside-safe-area" where details["overshootMm"] != nil: return written("overshootMm") + " mm outside"
        default: return messages.count < 2 ? nil : issue["problem"].map(Value.written) ?? readable(issue)
        }
    }

    /// A key for each finding, by which it is found again after the book changed: its code and place, not its measured values, and its number among those that
    /// share them. By row and item.
    static func keys(of rows: [CheckRow]) -> [[String]] {
        var seen: [ExactString: Int] = [:]
        return rows.map { row in
            row.items.map { issue in
                let place = [issue["code"] ?? issue["message"]] + (["spread", "cover", "page", "box", "element", "source"] as [ExactString]).map { issue[$0] }
                let key = String(decoding: Value.list(place.map { $0 ?? .null }).data, as: UTF8.self), number = seen[ExactString(key), default: 0]
                seen[ExactString(key)] = number + 1
                return key + "\(number)"
            }
        }
    }
}

/// What Book check says of a problem, by its code: a short title, and, when the row is opened, what it means and what to do about it. The finding's own message and
/// suggestion are written for `check_book`.
struct CheckText {
    let title: String, detail: String?, fix: String?
    init(_ title: String, _ detail: String? = nil, fix: String? = nil) { (self.title, self.detail, self.fix) = (title, detail, fix) }

    /// With what findings of the same problem have in common.
    static func of(_ issue: Issue) -> (key: String, text: CheckText) {
        let code = issue.code ?? ""
        // One that no page reports (an asset no page uses) is another problem than one that print needs.
        if code == "source-unavailable" || code == "project-input", let state = issue.fields.string("state"), let text = states[state] {
            return (code + ":" + state, code == "project-input" ? CheckText(text.title + " (not placed)", text.detail, fix: text.fix) : text)
        }
        // A finding that names no problem of its own, such as a render that failed: its message is all there is.
        if code.isEmpty { return ("message:" + issue.message, CheckText(issue.message.withoutStop)) }
        if let text = texts[code] { return (code, text) }
        let isTemplates = code.starts(withBytesOf: "template:")
        return (code, CheckText(title(of: code), fix: isTemplates ? issue.fields.truthy("suggestion").map(Value.written) : nil))
    }
    /// A code in words, such as a template's own: `template:missing-caption` is "Missing caption".
    private static func title(of code: String) -> String {
        let words = (code.starts(withBytesOf: "template:") ? String(decoding: code.utf8.dropFirst(9), as: UTF8.self) : code).replacingOccurrences(of: "-", with: " ").unicodeScalars
        return (words.first.map { String($0).uppercased() } ?? "") + String(words.dropFirst())
    }

    private static let texts: [String: CheckText] = [
        // A to-do while the book grows: only export reports it as an error.
        "page-sequence": CheckText("Pages to fit the format before export", fix: "Add, remove or move spreads, or change a layout."),
        // A layout of the wrong kind or side, after a format switch: an error everywhere.
        "layout-format-mismatch": CheckText("Layouts don’t fit the format", fix: "Choose a layout that fits the format, or switch back to the earlier format."),
        "book-empty": CheckText("No spreads yet", fix: "Add a spread."),
        "format-unavailable": CheckText("Format no longer offered", fix: "Choose a format in the book settings."),
        "cover-page-count": CheckText("Cover needs a page count"),
        "cover-page-sequence": CheckText("Pages don’t fit the cover"),
        "cover-layout-unavailable": CheckText("No cover layout", fix: "Choose a cover layout in the Inspector."),
        "photo-box-empty": CheckText("Empty photo box", "It prints nothing, so the page may print blank where it is.", fix: "Place a photo, or choose a layout without the box."),
        "photo-set-below-min": CheckText("Photo set needs more photos", fix: "Add photos to the set, or choose a layout without it."),
        "photo-set-over-max": CheckText("More photos than the set shows", "The layout shows the first ones; the others stay in the set but do not print.",
                                        fix: "Remove photos from the set, or choose a layout that shows more."),
        "photo-resolution-low": CheckText("Low resolution", "Too few pixels for the size it prints at.", fix: "Zoom the crop out, use a larger photo, or choose a layout with a smaller box."),
        "photo-missing": CheckText("Photo missing", "The photo can’t be found, and nothing stands in for it.", fix: "Locate the original, or choose another photo."),
        "text-source-missing": CheckText("Text missing", "The text’s file can’t be found.", fix: "Locate it, or choose another text."),
        "file-missing": CheckText("File missing", fix: "Choose the file again."),
        "file-unreadable": CheckText("File can’t be read", fix: "Choose the file again."),
        "file-type": CheckText("Wrong type of file", fix: "Choose another file."),
        "outside-bleed": CheckText("Runs off the page"),
        "text-overflow": CheckText("Text doesn’t fit", "Part of the text has no room in its boxes.", fix: "Add a spread that continues it, or shorten it."),
        "text-box-unused": CheckText("Text box left empty", "The text ends before this box.", fix: "Take the text out of the box, or use a smaller layout."),
        "text-too-small": CheckText("Text too small to print", "It is smaller than the format allows."),
        "text-outside-safe-area": CheckText("Text too close to the edge", "It runs out of the format’s safe area and may be trimmed."),
        "text-overlap": CheckText("Text overlaps"),
        "text-clipped": CheckText("Text cut off"),
        "text-overflows-box": CheckText("Text runs out of its box"),
        "text-stroked": CheckText("Stroked text"),
        "text-frontmatter-invalid": CheckText("Text header can’t be read"),
        "text-lang-invalid": CheckText("Text language not recognized", fix: "Write a language such as de or de-CH in the text’s lang header."),
        "cover-text-near-fold": CheckText("Cover text near a fold"),
        "rendered-image-failed": CheckText("Picture not drawn"),
        "rendered-image-raster": CheckText("Picture prints as pixels"),
        "photo-render-failed": CheckText("Photo box failed"),
        "photo-decode-failed": CheckText("Photo can’t be shown", fix: "Replace its file, or choose another photo."),
        "photo-decode": CheckText("Photo can’t be shown", fix: "Replace its file, or choose another photo."),
        "layout-render-failed": CheckText("Layout failed"),
        "layout-slow": CheckText("Layout is slow", "The template takes long to render it, so its sheets are slow to open. It prints as usual."),
        "render-impure": CheckText("Layout depends on something outside the book"),
        "source-reshaped": CheckText("Photo changed its shape", "It has another aspect ratio in its source than when it was placed.", fix: "Check how it is cropped."),
        "source-out-of-date": CheckText("Preview out of date", "The photo is shown as it was before its latest edit in its source. Export prints it as it is now.",
                                        fix: "Return to Lightroom’s Library, or choose Refresh from Lightroom Classic in the asset’s menu."),
        "parameter-invalid": CheckText("Setting not allowed"),
        "typescript-error": CheckText("TypeScript error"),
        "content-undeclared": CheckText("Content without a box"),
        "element-undeclared": CheckText("Settings without an element"),
        "font-load-failed": CheckText("Font not loaded"),
        "font-load": CheckText("Font not loaded"),
        "font-coverage": CheckText("Characters missing from a font"),
        "anchor-missing": CheckText("Reference without a target"),
        "anchor-ambiguous": CheckText("Reference with several targets"),
        "facing-cycle": CheckText("Both pages align to each other", "Each page reads its facing page’s layout, so neither can go first.",
                                  fix: "Have only one side align to the facing page, or switch one page to a fixed layout."),
        "credit-conflict": CheckText("Conflicting credits"),
        "credit-unprinted": CheckText("Credit not printed", fix: "Add a spread that prints the credits."),
        "template-dependencies": CheckText("Template packages", fix: "Choose Rebuild Template Dependencies."),
        "pdf-resource": CheckText("PDF problem"),
        "pdf-file-size": CheckText("PDF too large"),
    ]
    /// A source that cannot be used, by its state: print needs its original, whatever stands in for it on the page.
    private static let states: [String: CheckText] = [
        "missing": CheckText("Original missing", fix: "Locate the original, or reconnect the drive it is on."),
        "unapproved": CheckText("Original needs approval", "This book links a file that was not approved on this Mac.", fix: "Locate the original to approve it."),
        "unreadable": CheckText("Original can’t be read"),
        "denied": CheckText("No access to the original", fix: "Allow ImageFlow to read it in System Settings → Privacy & Security."),
        "offline": CheckText("Original can’t be reached", fix: "Open the photo’s app, or reconnect its server."),
        "needs-sign-in": CheckText("Original needs a sign-in"),
        // Available, but not as an original: an export whose provider produced only a preview.
        "available": CheckText("Only a preview is here", fix: "Export on a Mac that can read the original."),
    ]
}

/// The rows with everything that is said of each place worked out, as the app's panel takes them (`BookCheckRow`).
struct CheckPanel {
    /// What was drawn (`RenderProject`): its project, photos and sources.
    let book: Record

    func rows(_ errors: [Issue], _ warnings: [Issue]) -> [BookCheckRow] {
        let rows = CheckRow.all(errors, warnings), names = SourceNames(of: errors + warnings, in: book), readable = names.message(of:)
        return zip(rows, CheckRow.keys(of: rows)).map { row, keys in
            let messages = row.messages(readable)
            let items = zip(row.items, keys).map { issue, key in item(issue, key, row.place(of: issue, messages, readable), names) }
            return BookCheckRow(key: row.key, level: row.level, title: row.text.title, detail: row.text.detail, fix: row.text.fix, messages: messages, away: row.note?.reason.rawValue,
                                scoped: row.note.map { scoped($0, row.items) }, items: items)
        }
    }
    /// The title of a row about originals that are elsewhere, when only those of one spread, or of the cover, are listed.
    private func scoped(_ note: AwayNote, _ items: [Issue]) -> [String: String] {
        Dictionary(items.compactMap(\.sheet).unique.map { sheet in (sheet.text, AwayNote(note.reason, items.filter { $0.sheet == sheet }).text) }) { one, _ in one }
    }
    private func item(_ issue: Issue, _ key: String, _ text: String?, _ names: SourceNames) -> BookCheckRow.Item {
        func said(_ key: ExactString) -> String? { issue.fields.truthy(key)?.text?.text }
        let path = said("path"), line = issue.fields.whole("line"), file = path.map { " (" + [$0, line.map(String.init)].compactMap { $0 }.joined(separator: ":") + ")" }
        return BookCheckRow.Item(key: key, spread: said("spread"), cover: issue.isOnCover ? true : nil, page: said("page"), box: said("box"), element: said("element"),
                                 source: names.source(of: issue).map { .init(kind: $0.kind, id: issue.source?.text ?? "", name: $0.name) }, text: text.flatMap { $0.isEmpty ? nil : $0 }, copy: issue.text + (file ?? ""),
                                 path: path, line: line, column: issue.fields.whole("column"))
    }
}

/// What the sources of a book are called where a finding names one.
struct SourceNames {
    private let book: Record
    /// Of the texts that the findings name, which are read once.
    private let headings: [ExactString: String]
    init(of issues: [Issue], in book: Record) {
        let references = book.record("project").record("texts"), texts = book.record("texts")
        headings = Dictionary(issues.compactMap(\.source).unique.compactMap { id in
            texts[id]?.text.flatMap { TextExcerpt($0.text, dialect: references[id]?.record?.string("dialect")).heading }.map { (id, $0) }
        }) { one, _ in one }
        self.book = book
    }

    /// A photo goes by its title; a text by its first heading, as in the asset strip, or else by its file.
    func source(of issue: Issue) -> (kind: String, name: String, path: String?)? {
        guard let source = issue.source, !source.text.isEmpty else { return nil }
        let kind = issue.fields.truthy("sourceKind")?.text, project = book.record("project")
        let photo = book.record("photos")[source]?.record, status = book.record("sources")[ExactString("photo:" + source.text)]?.record
        if kind == nil || kind == "photo", photo != nil || status != nil {
            return ("photo", (photo?.truthy("title") ?? status?.truthy("name")).map(Value.written) ?? source.text, status?.record("locator").string("path"))
        }
        func path(in registry: ExactString) -> String? { project.record(registry)[source].map { $0.text?.text ?? $0.record?.string("path") ?? "" } }
        if kind == nil || kind == "markdown", let path = path(in: "texts") { return ("text", headings[source] ?? Self.fileName(path), path) }
        return path(in: "files").map { ("file", Self.fileName($0), $0) }
    }
    /// The name of a file without the ID that ImageFlow stores a copy under.
    static func fileName(_ path: String) -> String {
        let name = path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).last.map { String(decoding: $0, as: UTF8.self) } ?? path
        return name.prefixMatch(of: #/(?:ph|tx|fl)-[a-f0-9\-]{12}-/#).map { String(name[$0.range.upperBound...]) } ?? name
    }

    /// The message of a finding with the name of its source.
    func message(of issue: Issue) -> String {
        guard let source = source(of: issue), let id = issue.source else { return issue.message }
        return Self.named(issue.message, id: id.text, path: source.path, name: source.name)
    }
    /// A message with the name of its source in place of its stored path and ID. An ID that is only letters may be a word of the message as well ("text", "a"),
    /// so it counts as the ID only after the kind of thing it names.
    static func named(_ message: String, id: String, path: String?, name: String) -> String {
        let path = path.flatMap { $0.isEmpty ? nil : $0 }
        // Most messages name neither.
        guard [id, path].compactMap({ $0 }).contains(where: { message.range(of: $0, options: .literal) != nil }) else { return message }
        let isWord = !id.isEmpty && id.unicodeScalars.allSatisfy { $0.properties.generalCategory.isLetter }
        let token = (isWord ? "(?<=(?<![A-Za-z0-9_])(?:photo|text|markdown|source|file|asset) )" : "") + "(?<![\\p{L}\\p{N}_./\\-])" + NSRegularExpression.escapedPattern(for: id)
            + "(?![\\p{L}\\p{N}_/\\-]|\\.[\\p{L}\\p{N}])"
        // In one pass, so that a name which holds the ID is not replaced in turn.
        let pattern = ([path.map(NSRegularExpression.escapedPattern), token].compactMap { $0 }).joined(separator: "|")
        guard let names = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return message }
        let text = message as NSString
        var result = "", end = 0
        for match in names.matches(in: message, range: NSRange(location: 0, length: text.length)) {
            let found = text.substring(with: match.range)
            result += text.substring(with: NSRange(location: end, length: match.range.location - end))
            result += ExactString(found) == ExactString(id) || path.map { ExactString($0) == ExactString(found) } == true ? name : found
            end = match.range.location + match.range.length
        }
        return result + text.substring(from: end)
    }
}

private extension Unicode.GeneralCategory {
    var isLetter: Bool { [.uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter].contains(self) }
}
