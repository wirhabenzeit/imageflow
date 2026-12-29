/// One of the operations a batch consists of. Each has a file of its own in this folder and a line in `bookCommands`.
///
/// What it may do to the book, and how it reports it, is what `CommandRun` offers. It throws a `CommandError` with the
/// code and message of the TypeScript rules when it refuses.
protocol BookCommand: SendableMetatype {
    /// The operation's `op`.
    static var name: String { get }
    /// Its other fields.
    static var shape: OperationShape { get }
    /// Reads the fields; their form was checked against `shape`.
    init(_ fields: OperationFields) throws
    func run(in run: inout CommandRun) throws
}

/// The commands there are, in four groups that can grow side by side (mac/CORE-COMMANDS.md). A new one is added to the
/// list of its group, in the file the list is in.
let bookCommands: [any BookCommand.Type] = spreadCommands + valueCommands + boxCommands + sourceCommands

/// The operations of `projectOperationSchema` in its order, which is how its message lists them.
private let operationNames = [
    "set_title", "select_format", "set_parameter", "reset_parameter", "insert_list_item", "update_list_item", "remove_list_item",
    "move_list_item", "insert_spread", "insert_page_pair", "clear_page", "swap_pages", "duplicate_spread", "move_spread", "remove_spread",
    "switch_layout", "assign_source", "replace_source", "remove_sources", "clear_box", "place_kept", "discard_kept", "swap_content", "set_crop", "turn_photo", "add_set_items",
    "remove_set_item", "move_set_item", "set_photo_metadata"]

/// Checks a whole batch and reads its operations (`projectOperationsSchema`). An operation of the TypeScript rules that
/// has none among `known`, the Swift commands, is refused as `UNSUPPORTED_OPERATION`.
func readOperations(_ operations: JSON, limit: Int?, known: [any BookCommand.Type] = bookCommands) throws -> [any BookCommand] {
    guard let items = operations.array?.items else { throw CommandError(invalid: Check.expected("array", operations)) }
    // Before the operations themselves are looked at, as zod does.
    if let limit, items.count > limit { throw CommandError(invalid: "Too big: expected array to have <=\(limit) items") }
    if items.isEmpty { throw CommandError(invalid: "Too small: expected array to have >=1 items") }
    return try items.enumerated().map { index, item -> any BookCommand in
        guard let object = item.object else { throw CommandError(invalid: Check.expected("object", item), operationIndex: index) }
        let name = object.string("op") ?? ""
        guard let command = known.first(where: { sameBytes($0.name, name) }) else {
            if operationNames.contains(where: { sameBytes($0, name) }) {
                throw CommandError("UNSUPPORTED_OPERATION", "The operation " + name + " is not available here yet.", operationIndex: index)
            }
            throw CommandError(invalid: "Invalid discriminator value. Expected " + operationNames.map { "'" + $0 + "'" }.joined(separator: " | "), operationIndex: index)
        }
        let shape = OperationShape([OperationShape.required("op", .anything)] + command.shape.fields, rule: command.shape.rule)
        if let problem = shape.check.problem(item) { throw CommandError(invalid: problem, operationIndex: index) }
        return try command.init(OperationFields(object))
    }
}
