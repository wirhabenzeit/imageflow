/// The order of the members in the files of a book, which no snapshot has: every record of one is sorted by its keys.
public enum MemberOrder {
    /// `new` with its members in the order that this Mac's file has them in, and what is new behind them. Without this each version that
    /// is taken in would move lines nobody has touched, and sort the photos and texts by their IDs, which is what "Import Order" goes by (#617).
    public static func ordered(_ new: JObject, like old: JObject) -> JObject { ordered(.object(new), like: .object(old)).object ?? new }
    private static func ordered(_ new: JSON, like old: JSON?) -> JSON {
        guard let old else { return new }
        if let new = new.object, let old = old.object {
            let keys = old.keys.filter(new.has), known = Set(keys.map(ExactString.init))
            return .record((keys + new.keys.filter { !known.contains(ExactString($0)) }).map { ($0, ordered(new[$0]!, like: old[$0])) })
        }
        guard let items = new.array?.items, let before = old.array?.items else { return new }
        // Spreads are known by their IDs, wherever they are now. Other lists have none.
        func id(_ item: JSON) -> ExactString? { item.object?.string("id").map(ExactString.init) }
        let byID = Dictionary(before.compactMap { item in id(item).map { ($0, item) } }) { one, _ in one }
        return .list(items.enumerated().map { index, item in ordered(item, like: id(item).map { byID[$0] } ?? (index < before.count ? before[index] : nil)) })
    }
}
