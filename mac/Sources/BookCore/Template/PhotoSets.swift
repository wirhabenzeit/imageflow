// src/photo-sets.ts. A photo set of a layout shows any number of photos. A state lists the items of each set by key, and
// every item is a box of the state.

/// The sets of one state: a spread's, or one of its pages'.
struct PhotoSets {
    private let sets: [(id: String, items: [String])]
    init(of state: JObject?) { sets = state?.object("sets")?.entries.map { ($0.key, $0.value.array?.strings ?? []) } ?? [] }
    init(of state: Record) { sets = state["sets"]?.record?.entries.map { ($0.key.text, ($0.value.list ?? []).compactMap(\.text?.text)) } ?? [] }

    var allItems: [String] { sets.flatMap(\.items) }
    func items(of set: String) -> [String] { sets.first { sameBytes($0.id, set) }?.items ?? [] }
    /// `itemSet`: the set that has this box as an item.
    func set(holding box: String) -> String? { sets.first { $0.items.contains { sameBytes($0, box) } }?.id }

    /// `boxDeclaration`: what a layout declares for a box that content can be in, fixed or an item of a set. The ID of a
    /// set is none. An item beyond what the set shows has a declaration only if `beyondMax`.
    func declaration(of box: String, in layout: Layout?, beyondMax: Bool = false) -> Box? {
        if let fixed = layout?.boxes[box] { return fixed.kind == .photoSet ? nil : fixed }
        guard let set = self.set(holding: box), let declared = layout?.boxes[set], declared.kind == .photoSet,
              let index = items(of: set).firstIndex(where: { sameBytes($0, box) }), beyondMax || index < declared.max ?? .max else { return nil }
        // "Phone photos 3": what the editor names an item by.
        return Box(kind: .photo, label: declared.label + " \(index + 1)", parameters: declared.parameters)
    }
}

/// Changes a state in place.
enum PhotoSetEdit {
    /// `removeSetItem`: false when the box is no item. A set without items is no set.
    @discardableResult
    static func remove(_ box: String, from state: JObject) -> Bool {
        guard let set = PhotoSets(of: state).set(holding: box), let sets = state.object("sets") else { return false }
        state.object("boxes")?[box] = nil
        let left = PhotoSets(of: state).items(of: set).filter { !sameBytes($0, box) }
        sets[set] = left.isEmpty ? nil : strings(left)
        if sets.isEmpty { state["sets"] = nil }
        return true
    }
    static func setItems(_ items: [String], of set: String, in state: JObject) { state.child("sets")[set] = strings(items) }

    private static func strings(_ items: [String]) -> JSON { .list(items.map { .string($0) }) }

    /// `newSetItemKey`: the set's ID, a hyphen and 8 random characters; nothing in the layouts, the spread or `taken` has it.
    static func newKey(in set: String, layouts: OrderedMap<Layout>, spread: JObject, taken: [String] = [], random: RandomBytes) -> String {
        var used = Set(taken.map(ExactString.init))
        for (_, layout) in layouts.entries { used.formUnion(layout.boxes.keys.map(ExactString.init)) }
        for state in [spread] + PageSide.allCases.compactMap({ spread.object("pages")?.object($0.rawValue) }) {
            used.formUnion((state.object("boxes")?.keys ?? []).map(ExactString.init))
            used.formUnion(PhotoSets(of: state).allItems.map(ExactString.init))
        }
        for aside in spread.array("displaced")?.items ?? [] { if let box = aside.object?.string("box") { used.insert(ExactString(box)) } }
        while true {
            let key = set + "-" + random.next(8).map { String($0 % 36, radix: 36) }.joined()
            if !used.contains(ExactString(key)) { return key }
        }
    }
}

/// Where new keys come from; the tests give the bytes the TypeScript rules drew.
public struct RandomBytes: Sendable {
    let next: @Sendable (Int) -> [UInt8]
    public init(next: @escaping @Sendable (Int) -> [UInt8]) { self.next = next }
    /// A new ID of a spread, `crypto.randomUUID()`: version 4, in lower case.
    func uuid() -> String {
        var bytes = next(16)
        bytes[6] = bytes[6] & 0x0F | 0x40
        bytes[8] = bytes[8] & 0x3F | 0x80
        let hex = bytes.map { byte in (byte < 16 ? "0" : "") + String(byte, radix: 16) }
        return [hex[0..<4], hex[4..<6], hex[6..<8], hex[8..<10], hex[10..<16]].map { $0.joined() }.joined(separator: "-")
    }
    public static let system = RandomBytes { count in (0..<count).map { _ in UInt8.random(in: 0...255) } }
}
