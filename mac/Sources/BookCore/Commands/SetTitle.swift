/// `set_title`: renames the book.
struct SetTitle: BookCommand {
    static let name = "set_title"
    static let shape = OperationShape([OperationShape.required("title", .title)])

    private let title: ExactString
    init(_ fields: OperationFields) throws { title = ExactString(trimmed(try fields.text("title"))) }

    func run(in run: inout CommandRun) throws {
        if run.book.title == title { return }
        run.set(title: title)
        run.changedEverywhere("Updated book title", reflow: false)
    }
}
