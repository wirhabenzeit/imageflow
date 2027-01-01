/// `select_format`: chooses one of the template's print formats. Later operations of the batch see the new one, with the
/// cover layouts it offers. Layouts that do not fit it stay as they are; the book check reports those.
struct SelectFormat: OperationCommand {
    static let shape = OperationShape([OperationShape.required("format", .id)])

    private let format: String
    init(_ format: ExactString) throws { self.format = try Check.id.take(format) }

    func run(in run: inout CommandRun) throws {
        if !run.template.knows(format: format) { throw CommandError("FORMAT_NOT_FOUND", "Unknown print format " + format + ".") }
        let isNew = run.book.chosenFormat != ExactString(format)
        run.choose(format: format)
        if isNew { run.changedEverywhere("Selected print format " + format, reflow: true) }
    }
}
