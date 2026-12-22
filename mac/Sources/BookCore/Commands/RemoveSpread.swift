/// `remove_spread`: takes a spread out of the book with all it holds. Its photos and texts stay listed. Any spread can go,
/// also one that the format needs at an end of the book.
struct RemoveSpread: BookCommand {
    static let name = "remove_spread"
    static let shape = OperationShape([OperationShape.required("spread", .spread)])

    private let spread: String
    init(_ fields: OperationFields) throws { spread = try fields.text("spread") }

    func run(in run: inout CommandRun) throws {
        let removed = run.removeSpread(at: try run.position(of: spread))
        run.changed("Removed spread " + removed.id.text, [removed.id], reflow: true)
    }
}
