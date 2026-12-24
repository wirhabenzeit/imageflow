/// `discard_kept`: takes content that a layout change set aside out of its spread. The photo or text stays in the book, and the box keeps its parameters.
struct DiscardKept: BookCommand {
    static let name = "discard_kept"
    static let shape = OperationShape(KeptAddress.fields, rule: OperationShape.addressProblem)

    private let address: KeptAddress
    init(_ fields: OperationFields) throws { address = try KeptAddress(fields) }

    func run(in run: inout CommandRun) throws {
        let (item, sheet, id) = try address.find(in: run), state = item.location.state(in: sheet)
        var what = item.content.key + " " + item.source
        if let items = item.items, let state {
            for key in items { PhotoSetEdit.remove(key, from: state) }
            what = "photo set " + item.box + " (\(items.count)" + (items.count == 1 ? " photo)" : " photos)")
        } else if item.displaced != nil { item.setDisplaced(nil, in: sheet) } else { state?.child("boxes")[item.box] = BoxContent.box(item.state(in: sheet), holding: nil) }
        try run.save(sheet, of: address.sheet)
        run.changed("Discarded " + what + ", which was set aside", [id])
    }
}
