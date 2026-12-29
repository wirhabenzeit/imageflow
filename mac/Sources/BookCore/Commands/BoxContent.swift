/// What travels when a photo or text goes to another box (`content` of src/layouts.ts): the assignment, the focus of the
/// crop and how the photo is turned. Crops were made for the frame of a box, and its parameters belong to it, so both stay.
struct BoxContent {
    let kind: Content
    let source: String
    private let fields: [(String, JSON)]

    /// nil for an empty box.
    init?(of box: JObject?) {
        guard let box, let kind = Content(of: box), let source = box.string(kind == .photo ? "photo" : "text") else { return nil }
        self.kind = kind; self.source = source
        fields = (kind == .photo ? ["photo", "focus", "rotation", "mirror"] : ["text"]).compactMap { key in box[key].map { (key, $0) } }
    }

    /// Persisted box properties that belong to the assigned content and are cleared on replacement or clear.
    static let clearedKeys: [ExactString] = ["photo", "text", "crops", "focus", "rotation", "mirror"]

    /// A box with this content, or empty: its parameters and what a newer version saved with it stay (`boxBase`).
    static func box(_ box: JObject?, holding content: BoxContent?) -> JSON {
        let own = (box?.entries ?? []).filter { key, _ in
            !Self.clearedKeys.contains(ExactString(key)) && !sameBytes("params", key)
        }
        return .record(own.map { ($0.key, $0.value) } + [("params", box?["params"] ?? .record())] + (content?.fields ?? []))
    }
}

/// Two states of the book as copies that can be changed in place: one copy if they are the same, or on the same sheet.
struct StatePair {
    let from: JObject, to: JObject
    let fromSheet: JObject, toSheet: JObject
    private let places: (from: CommandRun.Located, to: CommandRun.Located)

    init(_ from: CommandRun.Located, _ to: CommandRun.Located) {
        places = (from, to)
        fromSheet = from.sheet.record.object
        toSheet = from.sheet.id == to.sheet.id ? fromSheet : to.sheet.record.object
        func state(_ located: CommandRun.Located, in sheet: JObject) -> JObject { (located.address.page.map { StateLocation.page($0) } ?? .spread).state(in: sheet) ?? sheet }
        self.from = state(from, in: fromSheet)
        self.to = state(to, in: toSheet)
    }
    var isOneState: Bool { from === to }
    var sheets: [ExactString] { unique([places.from.sheet.id, places.to.sheet.id]) }

    /// Puts the changed sheets back into the book.
    func save(in run: inout CommandRun) throws {
        try run.save(fromSheet, as: places.from)
        if toSheet !== fromSheet { try run.save(toSheet, as: places.to) }
    }
}
