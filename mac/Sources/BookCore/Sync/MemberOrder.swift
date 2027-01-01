/// The order of the members in the files of a book, which no snapshot has: every record of one is sorted by its keys.
public enum MemberOrder {
    /// `new` with its members in the order that this Mac's file has them in, and what is new behind them. Without this each version that
    /// is taken in would move lines nobody has touched, and sort the photos and texts by their IDs, which is what "Import Order" goes by (#617).
    public static func ordered(_ new: Record, like old: Record) -> Record { ordered(.record(new), like: .record(old)).record ?? new }
    private static func ordered(_ new: Value, like old: Value?) -> Value {
        guard let old else { return new }
        if let new = new.record, let old = old.record {
            let keys = old.keys.filter(new.has), known = Set(keys)
            return .record((keys + new.keys.filter { !known.contains($0) }).map { ($0.text, ordered(new[$0]!, like: old[$0])) })
        }
        guard let items = new.list, let before = old.list else { return new }
        // Spreads are known by their IDs, wherever they are now. Other lists have none.
        func id(_ item: Value) -> ExactString? { item.record?.string("id").map(ExactString.init) }
        let byID = Dictionary(before.compactMap { item in id(item).map { ($0, item) } }) { one, _ in one }
        return .list(items.enumerated().map { index, item in ordered(item, like: id(item).map { byID[$0] } ?? (index < before.count ? before[index] : nil)) })
    }
}
