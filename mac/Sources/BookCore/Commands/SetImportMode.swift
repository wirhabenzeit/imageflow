/// `set_import_mode`: whether files that are imported from now on are copied into the book ("copy") or stay where they are ("link"). What the book has already stays as it is.
/// The TypeScript rules have no such operation: there the editor changes the book itself, so agents are not offered it.
struct SetImportMode: BookCommand {
    static let name = "set_import_mode"
    static let shape = OperationShape([OperationShape.required("mode", .oneOf("copy", "link"))])

    private let mode: String
    init(_ fields: OperationFields) throws { mode = try fields.text("mode") }

    func run(in run: inout CommandRun) throws {
        // A book that does not say copies.
        if (run.book.chosenImportMode ?? "copy") == mode { return }
        run.set(importMode: ExactString(mode))
        run.changed(mode == "copy" ? "Imported files are copied into the book." : "Imported files stay where they are.", [])
    }
}
