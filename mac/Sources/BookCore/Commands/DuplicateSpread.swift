/// `duplicate_spread`: adds a copy of a spread with all it holds, also what it does not show. It goes behind the original
/// unless the operation says where.
struct DuplicateSpread: OperationCommand {
    static let shape = OperationShape([OperationShape.required("spread", .spread)] + SpreadInsertion.fields)

    private let spread: String, insertion: SpreadInsertion
    init(_ spread: ExactString, at place: NewSpreadPlace) throws {
        self.spread = try Check.spread.take(spread)
        insertion = try SpreadInsertion(place, otherwise: .after(spread.text))
    }

    func run(in run: inout CommandRun) throws {
        let source = run.book.spreads[try run.position(of: spread)]
        let position = try insertion.position(for: source.footprint, in: run)
        let id = try run.insertSpread(source.record.object, at: position, named: insertion.name)
        run.changed("Duplicated spread " + source.id.text + " as " + id.text, [id], reflow: true)
    }
}
