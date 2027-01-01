/// `set_import_mode`: whether files that are imported from now on are copied into the book ("copy") or stay where they are ("link"). What the book has already stays as it is.
/// The TypeScript rules have no such operation: there the editor changes the book itself, so agents are not offered it.
struct SetImportMode: OperationCommand {
    static let shape = OperationShape([OperationShape.required("mode", .oneOf("copy", "link"))])

    let mode: ImportMode

    func run(in run: inout CommandRun) throws {
        // A book that does not say copies.
        if (run.book.chosenImportMode ?? "copy") == mode.rawValue { return }
        run.set(importMode: ExactString(mode.rawValue))
        run.changed(mode == .copy ? "Imported files are copied into the book." : "Imported files stay where they are.", [])
    }
}
