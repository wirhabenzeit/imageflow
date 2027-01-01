/// The form that a book syncs in (docs/decisions/0020-sync-format-3.md). The book has it, not the app: only a book in the newest format has commits of version 3, and a book that nobody has
/// converted goes on in version 2, which ImageFlow 1.1 reads too. The number is that of the commit header.
enum SyncVersion: Int {
    case two = 2, three = 3

    init(ofBook project: Record) { self = BookSchema.isLegacy(project) ? .two : .three }
    /// The version of the snapshot that goes with such a header.
    var blob: Int { self == .two ? 1 : 2 }
}

extension Record {
    /// Whether this is the reference of a text or a file that is not in the book, in any format.
    var isLinkedReference: Bool { self["linked"]?.bool == true || self["linked"]?.record != nil }
}
extension JObject {
    /// Whether this is the reference of a text or a file that is not in the book, in any format.
    var isLinkedReference: Bool { self["linked"]?.bool == true || object("linked") != nil }
}
