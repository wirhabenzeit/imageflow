/// `set_title`: renames the book.
struct SetTitle: OperationCommand {
    static let shape = OperationShape([OperationShape.required("title", .title)])

    private let title: ExactString
    init(_ title: ExactString) throws { self.title = ExactString(trimmed(try Check.title.take(title))) }

    func run(in run: inout CommandRun) throws {
        if run.book.title == title { return }
        run.set(title: title)
        run.changedEverywhere("Updated book title", reflow: false)
    }
}
