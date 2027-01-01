/// `set_text_dialect`: what a text is written in besides Markdown, such as `obsidian` (src/dialects); null is plain Markdown. A dialect this version does not know is kept, as the book keeps it.
/// The TypeScript rules have no such operation: there the editor changes the book itself, so agents are not offered it.
struct SetTextDialect: OperationCommand {
    static let shape = OperationShape([OperationShape.required("text", .id), OperationShape.required("dialect", .nullable(dialectName))])
    private static let dialectName = Check { value in
        guard let name = value?.string else { return Check.expected("string", value) }
        return (1...64).contains(name.unicodeScalars.count) ? nil : "It has to be 1 to 64 characters long."
    }

    private let text: String, dialect: JSON
    init(_ text: ExactString, _ dialect: ExactString?) throws {
        self.text = try Check.id.take(text)
        self.dialect = try dialect.map { .string(try Self.dialectName.take($0)) } ?? .null
    }

    func run(in run: inout CommandRun) throws {
        let list = (run.book.texts.value.record?.object ?? JObject()).shallowCopy()
        guard let old = list[text] else { throw CommandError("SOURCE_NOT_FOUND", "Unknown text source " + text + ".") }
        // Of an entry that names the dialect: only that is taken from it.
        let new = withDialect(of: dialect.isNull ? .record() : .record([("dialect", dialect)]), old)
        if JSON.equal(old, new) { return }
        list[text] = new
        try run.save(texts: list)
        run.changed("Syntax changed.", run.users(ofText: ExactString(text)), reflow: true)
    }
}
