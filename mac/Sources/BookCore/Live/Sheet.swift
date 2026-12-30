/// The ID by which the exterior cover is addressed where a spread's ID stands otherwise (`coverInstance`).
public let coverID: ExactString = ".cover"

/// One spread, or the exterior cover, of an open book. It never changes: an edit replaces it, so the same sheet in two
/// states of the book means that nothing about it changed.
public final class Sheet: Sendable {
    /// What the sheet shows, as far as its place in the book is concerned.
    struct Footprint: Equatable, Sendable { let span: Span; let sides: [PageSide]? }

    public let id: ExactString
    public let record: Record
    let footprint: Footprint
    /// The sheet as it stands in project.json. Its indentation does not depend on its position, so a move keeps it.
    let json: [UInt8]
    private let indent: Int

    private init(id: ExactString, record: Record, footprint: Footprint, indent: Int) {
        self.id = id; self.record = record; self.footprint = footprint; self.indent = indent
        var json: [UInt8] = []
        json.reserveCapacity(1024)
        JSONText.write(record, indent: indent, to: &json)
        self.json = json
    }
    /// A spread as `BookSchema` has parsed it.
    convenience init(spread record: Record, _ template: Template) throws {
        guard let id = record["id"]?.text else { throw DocumentError("A spread has no ID.", at: ["project.json", "spreads"]) }
        let layout = record["split"]?.isTrue == true ? nil : record["definition"]?.text.flatMap { template.layouts[$0.text] }
        self.init(id: id, record: record, footprint: Footprint(span: layout?.span ?? .spread, sides: layout?.sides), indent: 4)
    }
    convenience init(cover record: Record) {
        self.init(id: coverID, record: record, footprint: Footprint(span: .spread, sides: nil), indent: 2)
    }

    /// The same sheet with one parameter's value changed, or without it: nothing else that is derived from the sheet depends
    /// on those. An element without parameters has no entry.
    func settingParameter(_ address: ParameterAddress, _ value: Value?) -> Sheet {
        let path = address.path
        var record = value.map { self.record.setting(path, $0) } ?? self.record.removing(path)
        if value == nil, case .element = address.owner, record.value(at: path.dropLast())?.record?.isEmpty == true { record = record.removing(path.dropLast(2)) }
        return Sheet(id: id, record: record, footprint: footprint, indent: indent)
    }

    /// Shown as two pages, each with a layout of its own.
    public var isSplit: Bool { record["split"]?.isTrue == true }
    /// The state that boxes, elements and parameters live in: a page's, or the sheet's own; nil for a page without one.
    public func state(_ page: PageSide?) -> Record? {
        guard let page else { return record }
        return record["pages"]?.record?[ExactString(page.rawValue)]?.record
    }
    func isSame(as other: Sheet) -> Bool { self === other || record == other.record }
}

/// A member of project.json that is not a spread or the cover (`"texts": {…}`), with its JSON.
final class Section: Sendable {
    let key: ExactString
    let value: Value
    let json: [UInt8]
    init(_ key: ExactString, _ value: Value) {
        self.key = key; self.value = value
        var json: [UInt8] = []
        JSONText.writeText(key.text, to: &json)
        json.append(contentsOf: ": ".utf8)
        JSONText.write(value, indent: 2, to: &json)
        self.json = json
    }
    func isSame(as other: Section) -> Bool { self === other || value == other.value }
}
