/// What carries out an operation of a batch. It is made of an `EditOperation` (`EditOperation.command`), and refuses there, as a `CommandError`, what the values of the
/// operation have wrong by themselves.
///
/// What it may do to the book, and how it reports it, is what `CommandRun` offers. It throws a `CommandError` with the
/// code and message of the TypeScript rules when it refuses.
protocol BookCommand {
    func run(in run: inout CommandRun) throws
}

/// The command of an operation that has a name. Each has a file of its own in this folder, and its place in the two lists of `EditOperation+Command.swift`.
protocol OperationCommand: BookCommand {
    /// The fields of a record that asks for it, without `op`.
    static var shape: OperationShape { get }
}

/// What the operations are called in the records of pages and agents. This is the list of them: the reader of records and the contract of the agents go by it.
public enum OperationName: String, CaseIterable, Sendable {
    // In the order in which a refusal lists them.
    case setTitle = "set_title", selectFormat = "select_format", setParameter = "set_parameter", resetParameter = "reset_parameter"
    case insertListItem = "insert_list_item", updateListItem = "update_list_item", removeListItem = "remove_list_item", moveListItem = "move_list_item"
    case insertSpread = "insert_spread", insertPagePair = "insert_page_pair", clearPage = "clear_page", swapPages = "swap_pages", duplicateSpread = "duplicate_spread"
    case moveSpread = "move_spread", removeSpread = "remove_spread", switchLayout = "switch_layout", assignSource = "assign_source", replaceSource = "replace_source"
    case removeSources = "remove_sources", clearBox = "clear_box", placeKept = "place_kept", discardKept = "discard_kept", swapContent = "swap_content", setCrop = "set_crop", turnPhoto = "turn_photo"
    case addSetItems = "add_set_items", removeSetItem = "remove_set_item", moveSetItem = "move_set_item", setPhotoMetadata = "set_photo_metadata"
    // Only the app and its pages ask for these.
    case addSources = "add_sources", relocateSources = "relocate_sources", moveSpreads = "move_spreads", dragContent = "drag_content", setImportMode = "set_import_mode"
    case setTextDialect = "set_text_dialect"

    /// Whether `apply_book_changes` takes it.
    public var isOffered: Bool {
        switch self {
        case .addSources, .relocateSources, .moveSpreads, .dragContent, .setImportMode, .setTextDialect: false
        default: true
        }
    }
    /// The operations of `apply_book_changes`.
    public static let offered = allCases.filter(\.isOffered)
}

/// Makes the commands of a whole batch. The first operation that is refused counts.
func commands(_ operations: [EditOperation], limit: Int?) throws -> [any BookCommand] {
    // Before the operations themselves are looked at, as zod does.
    if let limit, operations.count > limit { throw CommandError(invalid: "Too big: expected array to have <=\(limit) items") }
    if operations.isEmpty { throw CommandError(invalid: "Too small: expected array to have >=1 items") }
    return try operations.enumerated().map { index, operation in
        do { return try operation.command() } catch var error as CommandError {
            error.operationIndex = index
            throw error
        }
    }
}
