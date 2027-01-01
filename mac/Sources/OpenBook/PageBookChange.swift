import ImageFlowBookCore
import ImageFlowPageChannel

extension PageBookChange {
    /// As a page takes it in place, with the new data of the changed sheets. `book`: the one that the change leads to.
    init(_ change: LiveChange, to book: LiveBook) {
        func some<T>(_ list: [T]) -> [T]? { list.isEmpty ? nil : list }
        self.init()
        spreads = some(change.spreads.map { PageChangedSpread(index: $0.index, id: $0.id.text, state: .record(book.spreads[$0.index].record)) })
        switch change.order {
        case .same: break
        case .moved(let id, let from, let to): moved = PageMovedSpread(id: id.text, from: from, to: to)
        case .replaced(let start, let count, let ids): replaced = PageReplacedSpreads(start: start, count: count, ids: ids.map(\.text))
        }
        // Those of a sheet are in its data.
        parameters = some(change.parameters.filter { $0.address.sheet == nil }.map { PageChangedParameter(key: $0.address.key.text, value: $0.value) })
        if change.cover { cover = PageChangedCover(state: book.sheet(coverID).map { .record($0.record) }) }
        fields = some(change.fields.map { PageChangedField(key: $0.key.text, value: $0.value) })
        if !change.sources.isEmpty { sources = true }
    }
}
